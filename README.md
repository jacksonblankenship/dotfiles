# dotfiles

Reproducible development environment: personal config, machine bootstrap, and secrets wiring.
Goal: destroy a dev VM and rebuild an equivalent one from this repo in about 30 minutes.

- **Design and decisions:** [docs/design.md](docs/design.md)
- **Creating a VM on TrueNAS:** [docs/new-vm.md](docs/new-vm.md)

## Use

```
# Fresh Ubuntu 26.04 LTS box (cloud-init runs this on first boot)
curl -fsSL https://raw.githubusercontent.com/jacksonblankenship/dotfiles/main/bootstrap.sh | bash

# Existing box: re-run any time. It is idempotent.
~/dotfiles/bootstrap.sh
```

## Where things go

| Adding... | Put it in |
|---|---|
| An OS package or system service | `packages/apt.txt` |
| A language or runtime | `config/mise.toml` (or the project's own `mise.toml`) |
| A CLI tool | `packages/Brewfile` |
| An npm-only tool | `packages/bun-globals.txt` |
| A config file | `home/` (chezmoi source) |

## Test

```
scripts/test-in-container.sh   # bootstrap twice in a throwaway Ubuntu container; run 2 must change nothing
```
