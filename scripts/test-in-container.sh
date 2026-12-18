#!/usr/bin/env bash
# Run bootstrap.sh twice in a throwaway Ubuntu 26.04 container, as a normal user
# with passwordless sudo, using the working tree as it is (uncommitted changes
# included). The second run must change nothing. The host is not modified
# beyond Docker pulling the ubuntu image.
#
#   scripts/test-in-container.sh            # bootstrap twice, then check
#   scripts/test-in-container.sh --shell    # same, then drop into fish
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tty=(); [[ "${1:-}" == --shell ]] && tty=(-it)

docker run --rm "${tty[@]}" -v "$here:/src:ro" -e SHELL_AFTER="${1:-}" ubuntu:26.04 bash -euo pipefail -c '
  apt-get update -qq && apt-get install -y -qq sudo curl git ca-certificates >/dev/null
  useradd -m -s /bin/bash dev && echo "dev ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/dev
  cp -a /src /home/dev/dotfiles && chown -R dev:dev /home/dev/dotfiles
  run() { su - dev -c "bash ~/dotfiles/bootstrap.sh"; }
  echo "════ RUN 1 ════"; run
  echo "════ RUN 2 (must change nothing) ════"; run 2>&1 | tee /tmp/run2
  echo "════ CHECKS ════"
  su - dev -c "
    set -e
    eval \"\$(/home/linuxbrew/.linuxbrew/bin/brew shellenv)\"
    echo \"chezmoi drift: \$(chezmoi status | wc -l) files\"
    brew bundle check --file=~/dotfiles/packages/Brewfile
    echo \"mise missing: \$(cd ~ && mise ls --missing 2>/dev/null | wc -l)\"
    echo \"login shell: \$(getent passwd dev | cut -d: -f7)\"
    readlink ~/.config/mise/config.toml
    # Interactive fish, as you would use it. Prints each tool path, to check PATH order (node must come from mise).
    fish -i -c \"for c in claude codex opencode rtk herdr agent-browser nvim rg fd gh node bun pnpm pen ccstatusline; command -q \\\$c; and echo ok \\\$c (command -v \\\$c); or echo MISSING \\\$c; end\"
  "
  if grep -qE "updated |installing:|cloned|added |enabled |set to|removed |turned off" /tmp/run2; then echo "✗ run 2 changed something"; exit 1; else echo "✓ run 2 changed nothing"; fi
  if [[ "$SHELL_AFTER" == --shell ]]; then su - dev; fi
'
