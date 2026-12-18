#!/usr/bin/env bash
# Turn a fresh Ubuntu 26.04 LTS box into the dev environment, or bring an existing one
# back in line with this repo. Idempotent: safe to run any number of times, and a
# box that is already correct is left unchanged.
#
#   curl -fsSL https://raw.githubusercontent.com/jacksonblankenship/dotfiles/main/bootstrap.sh | bash
#   ~/dotfiles/bootstrap.sh
#
# Run as your normal user. It uses sudo for system steps.
# Never prompts, so cloud-init can run it on first boot with nobody watching.
#
# Environment overrides (mostly for testing):
#   DOTFILES_REPO   where to clone from   (default: the GitHub repo)
#   DOTFILES_DIR    where the checkout lives (default: ~/dotfiles)

set -euo pipefail

DOTFILES_REPO="${DOTFILES_REPO:-https://github.com/jacksonblankenship/dotfiles.git}"
DOTFILES_DIR="${DOTFILES_DIR:-$HOME/dotfiles}"
BREW_PREFIX=/home/linuxbrew/.linuxbrew

step() { printf '\n\033[1;34m▸ %s\033[0m\n' "$*"; }
note() { printf '  %s\n' "$*"; }
die()  { printf '\033[1;31m✗ %s\033[0m\n' "$*" >&2; exit 1; }

# Write stdin to a root-owned file only if the content differs.
# Returns 0 if the file changed, 1 if it was already correct.
install_file() {
  local dest="$1" mode="${2:-0644}" tmp
  tmp="$(mktemp)"; cat > "$tmp"
  if sudo cmp -s "$tmp" "$dest" 2>/dev/null; then rm -f "$tmp"; return 1; fi
  sudo install -D -m "$mode" -o root -g root "$tmp" "$dest"; rm -f "$tmp"
  note "updated $dest"
}

has_systemd() { [[ -d /run/systemd/system ]]; }

# Print the given apt packages that are not installed.
apt_missing() {
  local p
  for p in "$@"; do
    [[ "$(dpkg-query -W -f='${db:Status-Status}' "$p" 2>/dev/null)" == installed ]] || echo "$p"
  done
}

# Install the given apt packages that are missing; do nothing if none are.
apt_ensure() {
  local missing
  mapfile -t missing < <(apt_missing "$@")
  if (( ${#missing[@]} )); then
    note "installing: ${missing[*]}"
    sudo apt-get update -qq
    sudo apt-get install -y -qq --no-install-recommends "${missing[@]}"
  else
    note "all $# installed"
  fi
}

# ── Preflight ────────────────────────────────────────────────────────────────
(( EUID != 0 )) || die "Run as your normal user, not root. It uses sudo where needed."
sudo -n true 2>/dev/null || die "Needs passwordless sudo (cloud-init sets this up)."
# shellcheck source=/dev/null
. /etc/os-release
[[ "$ID" == ubuntu ]] || die "Expected Ubuntu, found $ID."
[[ "$VERSION_ID" == 26.04 ]] || note "Built for Ubuntu 26.04 LTS; this is $VERSION_ID. Continuing, but expect surprises."
CODENAME="$VERSION_CODENAME"
ARCH="$(dpkg --print-architecture)"
export DEBIAN_FRONTEND=noninteractive

# ── 1. The repo checkout ─────────────────────────────────────────────────────
step "Dotfiles checkout"
# Just enough to fetch the repo and vendor signing keys. The full OS base comes later.
apt_ensure git curl gnupg ca-certificates
if [[ -d "$DOTFILES_DIR/.git" ]]; then
  if [[ -z "$(git -C "$DOTFILES_DIR" status --porcelain)" ]]; then
    git -C "$DOTFILES_DIR" pull --ff-only --quiet && note "up to date with $(git -C "$DOTFILES_DIR" rev-parse --short HEAD)"
  else
    note "has uncommitted changes, so not pulling; using it as-is"
  fi
else
  git clone --quiet "$DOTFILES_REPO" "$DOTFILES_DIR" && note "cloned into $DOTFILES_DIR"
fi

# ── 2. apt sources from vendors ──────────────────────────────────────────────
step "apt sources"
sources_changed=false

if [[ ! -s /etc/apt/keyrings/docker.asc ]]; then
  sudo install -d -m 0755 /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg | sudo tee /etc/apt/keyrings/docker.asc >/dev/null
  sudo chmod a+r /etc/apt/keyrings/docker.asc
  sources_changed=true; note "added Docker signing key"
fi
install_file /etc/apt/sources.list.d/docker.list <<EOF && sources_changed=true
deb [arch=$ARCH signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $CODENAME stable
EOF

if [[ ! -s /usr/share/keyrings/1password-archive-keyring.gpg ]]; then
  curl -fsSL https://downloads.1password.com/linux/keys/1password.asc \
    | sudo gpg --batch --yes --dearmor --output /usr/share/keyrings/1password-archive-keyring.gpg
  sources_changed=true; note "added 1Password signing key"
fi
install_file /etc/apt/sources.list.d/1password.list <<EOF && sources_changed=true
deb [arch=$ARCH signed-by=/usr/share/keyrings/1password-archive-keyring.gpg] https://downloads.1password.com/linux/debian/$ARCH stable main
EOF
if [[ ! -s /etc/apt/keyrings/mise.asc ]]; then
  sudo install -d -m 0755 /etc/apt/keyrings
  curl -fsSL https://mise.jdx.dev/gpg-key.pub | sudo tee /etc/apt/keyrings/mise.asc >/dev/null
  sources_changed=true; note "added mise signing key"
fi
install_file /etc/apt/sources.list.d/mise.list <<EOF && sources_changed=true
deb [arch=$ARCH signed-by=/etc/apt/keyrings/mise.asc] https://mise.jdx.dev/deb stable main
EOF

$sources_changed || note "already configured"

# ── 2b. Ubuntu cleanup ───────────────────────────────────────────────────────
# Snap is off the ladder: nothing here installs through it. Remove it and pin it
# out so no apt package can pull it back in. Also silence Ubuntu Pro upsells.
step "Ubuntu cleanup"
cleaned=false
if [[ -z "$(apt_missing snapd)" ]]; then   # snapd is installed
  sudo apt-get purge -y -qq snapd >/dev/null
  sudo rm -rf /snap /var/snap /var/lib/snapd "$HOME/snap"
  note "removed snapd"; cleaned=true
fi
install_file /etc/apt/preferences.d/no-snapd <<'EOF' && cleaned=true
# Managed by dotfiles/bootstrap.sh: never install snapd.
Package: snapd
Pin: release *
Pin-Priority: -10
EOF
if command -v pro >/dev/null && ! sudo pro config show 2>/dev/null | grep -qiE '^apt_news[[:space:]]+false'; then
  sudo pro config set apt_news=false >/dev/null 2>&1 && { note "turned off Ubuntu Pro apt news"; cleaned=true; }
fi
if [[ -f /etc/default/motd-news ]] && grep -q '^ENABLED=1' /etc/default/motd-news; then
  sudo sed -i 's/^ENABLED=1/ENABLED=0/' /etc/default/motd-news; note "turned off login news"; cleaned=true
fi
$cleaned || note "already clean"

# ── 3. OS base packages ──────────────────────────────────────────────────────
step "OS base packages (apt)"
mapfile -t apt_pkgs < <(grep -vE '^\s*(#|$)' "$DOTFILES_DIR/packages/apt.txt")
apt_ensure "${apt_pkgs[@]}"

# ── 4. System config ─────────────────────────────────────────────────────────
step "System config"
changed=false
if has_systemd; then
  for svc in docker ssh qemu-guest-agent; do
    if ! systemctl is-enabled --quiet "$svc" 2>/dev/null || ! systemctl is-active --quiet "$svc"; then
      if sudo systemctl enable --now "$svc" >/dev/null 2>&1; then
        note "enabled $svc"; changed=true
      else
        note "could not enable $svc (fine if this machine lacks the device, e.g. guest agent outside a VM)"
      fi
    fi
  done
else
  note "no systemd here (container?), skipping services"
fi
if ! id -nG "$USER" | tr ' ' '\n' | grep -qx docker; then
  sudo usermod -aG docker "$USER"; note "added $USER to the docker group (takes effect at next login)"; changed=true
fi
FISH=/usr/bin/fish
if [[ "$(getent passwd "$USER" | cut -d: -f7)" != "$FISH" ]]; then
  sudo chsh -s "$FISH" "$USER"; note "login shell set to fish"; changed=true
fi
$changed || note "already configured"

# ── 5. Homebrew ──────────────────────────────────────────────────────────────
step "Homebrew"
if [[ ! -x "$BREW_PREFIX/bin/brew" ]]; then
  NONINTERACTIVE=1 bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
else
  note "already installed"
fi
eval "$("$BREW_PREFIX/bin/brew" shellenv)"
export HOMEBREW_NO_ENV_HINTS=1
command -v chezmoi >/dev/null || brew install --quiet chezmoi

# ── 6. Config files and everything above layer 1 ─────────────────────────────
# chezmoi writes config files and runs the run_onchange_ scripts, which install
# the Brewfile, mise languages and bun globals. Each script re-runs only when
# its list changed. --force: the repo wins over local edits to managed files.
step "chezmoi apply"
chezmoi init --source "$DOTFILES_DIR" --no-tty
chezmoi apply --force --no-tty

printf '\n\033[1;32m✓ Bootstrap complete.\033[0m Log out and back in for fish and the docker group.\n'
