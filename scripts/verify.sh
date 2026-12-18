#!/usr/bin/env bash
# shellcheck disable=SC2016  # single-quoted snippets run in a child shell on purpose
# Check that a dev VM came out right. Run it on the VM, as your user, after
# first boot. It changes nothing except running bootstrap.sh one more time,
# which must report no changes. Paste the output back if anything fails.
#
#   ~/dotfiles/scripts/verify.sh
#   ~/dotfiles/scripts/verify.sh --probe 10.0.0.1:22   # also check a LAN host is NOT reachable
#
# --probe may be given more than once. Each one should be something on your
# network the dev VM must not reach (the NAS, the router's admin port, ...).
set -uo pipefail

PROBES=()
while (( $# )); do
  case "$1" in
    --probe) PROBES+=("$2"); shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

fails=0 warns=0
pass() { printf '  \033[32m✓\033[0m %s\n' "$*"; }
fail() { printf '  \033[31m✗\033[0m %s\n' "$*"; fails=$((fails+1)); }
warn() { printf '  \033[33m!\033[0m %s\n' "$*"; warns=$((warns+1)); }
check() { local label="$1"; shift; if "$@" >/dev/null 2>&1; then pass "$label"; else fail "$label"; fi; }
section() { printf '\n\033[1m%s\033[0m\n' "$*"; }

[[ -x /home/linuxbrew/.linuxbrew/bin/brew ]] && eval "$(/home/linuxbrew/.linuxbrew/bin/brew shellenv)"

section "Machine"
# shellcheck source=/dev/null
. /etc/os-release
echo "  $PRETTY_NAME, kernel $(uname -r), $(nproc) CPUs, $(free -g | awk '/^Mem/{print $2}') GiB RAM"
root_gb=$(df -BG --output=size / | tail -1 | tr -dc 0-9)
if (( root_gb >= 50 )); then pass "root disk ${root_gb} GB (grown past the image size)"
else warn "root disk only ${root_gb} GB: was the zvol grown before first boot?"; fi
if grep -q avx2 /proc/cpuinfo; then pass "CPU exposes AVX2 (x86-64-v3)"; else fail "CPU lacks AVX2: set CPU mode to Host Passthrough"; fi

section "First boot"
ci=$(cloud-init status 2>/dev/null | awk '/^status:/{print $2}')
case "$ci" in
  done) pass "cloud-init finished" ;;
  running) fail "cloud-init still running: wait and re-run (cloud-init status --wait)" ;;
  *) fail "cloud-init status: ${ci:-unknown} (see: cloud-init status --long; sudo tail -50 /var/log/cloud-init-output.log)" ;;
esac
if sudo grep -qE '✗|Traceback' /var/log/cloud-init-output.log 2>/dev/null; then
  fail "errors in /var/log/cloud-init-output.log"
else pass "no errors in the first-boot log"; fi

section "System"
for svc in ssh docker qemu-guest-agent; do check "$svc running" systemctl is-active --quiet "$svc"; done
check "docker usable without sudo" docker info
check "snapd absent" bash -c '! dpkg-query -W -f="\${db:Status-Status}" snapd 2>/dev/null | grep -q installed'
check "password SSH login off" bash -c 'sudo sshd -T | grep -qx "passwordauthentication no"'
shell=$(getent passwd "$USER" | cut -d: -f7)
if [[ "$shell" == */fish ]]; then pass "login shell $shell"; else fail "login shell is $shell, expected fish"; fi

section "Dev environment"
check "chezmoi: no drift" bash -c '[[ -z "$(chezmoi status)" ]]'
check "Brewfile satisfied" brew bundle check --file="$HOME/dotfiles/packages/Brewfile"
check "mise: no missing tools" bash -c 'cd ~ && [[ -z "$(mise ls --missing 2>/dev/null)" ]]'
fish -i -c '
  for c in claude codex opencode rtk herdr agent-browser nvim rg fd gh node bun pnpm pen ccstatusline
    if command -q $c; echo "  ✓ $c  "(command -v $c); else; echo "  ✗ MISSING $c"; end
  end' 2>/dev/null | tee /tmp/verify-tools
fails=$((fails + $(grep -c MISSING /tmp/verify-tools)))
if grep -q '✓ node  .*mise' /tmp/verify-tools; then pass "node comes from mise"; else fail "node does not come from mise (PATH order)"; fi

section "Idempotency (bootstrap again, must change nothing)"
if bash "$HOME/dotfiles/bootstrap.sh" > /tmp/verify-run2 2>&1; then
  if grep -qE "updated |installing:|cloned|added |enabled |set to|removed |turned off" /tmp/verify-run2; then
    fail "bootstrap changed something on a re-run:"; grep -E "updated |installing:|cloned|added |enabled |set to|removed |turned off" /tmp/verify-run2 | sed 's/^/      /'
  else pass "bootstrap re-run changed nothing"; fi
else fail "bootstrap re-run failed (log: /tmp/verify-run2)"; tail -20 /tmp/verify-run2 | sed 's/^/      /'; fi

if (( ${#PROBES[@]} )); then
  section "Isolation (these must NOT be reachable)"
  for p in "${PROBES[@]}"; do
    if timeout 3 bash -c "exec 3<>/dev/tcp/${p%:*}/${p##*:}" 2>/dev/null; then
      warn "$p is reachable from this VM"
    else pass "$p blocked"; fi
  done
fi

section "Result"
if (( fails )); then echo "  $fails failed, $warns warnings"; exit 1
else echo "  all checks passed ($warns warnings)"; fi
