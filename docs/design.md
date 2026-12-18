# Dev Environment Design

Status: **Draft, awaiting sign-off**
Last updated: 2026-12-18

## Goal

Destroy a dev VM without hesitation and rebuild an equivalent one from this repo in about 30 minutes, on any host: the TrueNAS server today, any cloud provider tomorrow.

A change of taste (a new shell, a new tool, a new alias) is made once in this repo. Every box picks it up with one command.

## Principles

1. **Idempotent.** Every step can run any number of times. Running the full setup on a box that is already correct changes nothing and prints nothing alarming. Fresh install and update use the **same** path. There is no separate "first run" script that drifts from the "update" script.
2. **Repeatable.** Two boxes built from the same commit have the same tools and the same config. Versions are pinned where version differences matter (project languages, via each project's mise config). CLI tools track the latest release: two boxes built a month apart may have different `ripgrep` versions, and that is accepted. Pinning every CLI tool would make updates a chore and buy little.
3. **Convergent, not just additive.** Removing something from the repo removes it from the box. Otherwise every box slowly accumulates leftovers and stops matching the repo.
4. **The repo is the source of truth.** A change made by hand on a box doesn't exist until it is in the repo. If it is not here, the next rebuild loses it, and that is correct behavior.
5. **The box holds no state worth keeping.** Code lives in git remotes. Secrets live in 1Password. Caches rebuild themselves. Anything else that matters is named explicitly in [State](#state) below.
6. **The repo is public.** It holds no secrets and nothing that identifies clients, employers, internal hostnames or networks. Anything like that lives in 1Password or in the project that needs it.
7. **Least privilege.** The box gets only the credentials dev work needs, scoped as narrowly as each provider allows.

### How idempotency is checked

- Run the full setup twice on a fresh VM. The second run must make no changes.
- Drift checks (no changes made, report only):
  - `chezmoi diff`: config files differ from the repo
  - `brew bundle check`: Homebrew packages missing from the box
  - `mise outdated` / `mise ls --missing`: languages missing or out of date

## Layers

| Layer | What it holds | Tool | Changes |
|---|---|---|---|
| 1. OS base | Kernel-adjacent packages, system services, Docker, SSH server, 1Password CLI | apt | Rarely |
| 2. Languages | node, bun, python/uv, others as projects need them | mise | Per project |
| 3. CLI tools | Everything else you run in a terminal | Homebrew (Brewfile) | Often |
| 4. npm-only tools | Packages that ship only on npm | bun global installs (list in repo) | Occasionally |
| 5. Config | Shell, editor, git, agent config | chezmoi | Often |
| 6. Secrets | Tokens, keys, `.env` values | 1Password service account | When rotated |

## The install ladder

When adding any tool, take the first rung that fits:

1. **Part of the OS or a system service?** apt, via the fixed list in this repo.
2. **A programming language or runtime?** mise.
3. **A CLI tool?** Homebrew, added to the Brewfile. Prefer `homebrew-core`. A third-party tap is only as trustworthy as the project publishing it, so treat it like rung 5 when deciding.
4. **Ships only on npm?** `bun add -g`, added to the bun globals list.
5. **None of the above?** A manual installer, and only after reading what it does. It must be wrapped so it is idempotent: pin the version, verify a checksum, and skip if that version is already installed.

Rules that keep the ladder safe:

- **Never install a language with Homebrew.** Some tools pull node or python in as Homebrew dependencies. mise is activated *after* Homebrew in the shell config, so mise's per-project versions always win on PATH.
- **Agents follow the ladder too.** The ladder is copied into the global agent instructions so agents don't reach for `curl | sh` on their own.

## How it runs

### Fresh box

```
VM created (manual, in the host's UI)
  └─ bootstrap.sh  (one command, or run by cloud-init on first boot)
       ├─ apt: install the OS base list; add Docker's and 1Password's apt sources
       ├─ Homebrew: install if missing (one-time sudo to create its folder)
       ├─ brew install chezmoi
       └─ chezmoi init --apply <this repo>
            ├─ writes all config files (fish, git, nvim, agent config, …)
            ├─ run_onchange script: brew bundle (Brewfile)
            ├─ run_onchange script: mise install
            ├─ run_onchange script: bun globals
            └─ run_onchange script: set fish as login shell, if not already
```

**Fully automatic, no prompts.** The VM configures itself on first boot with nobody watching, using cloud-init. TrueNAS has no cloud-init settings of its own, but cloud-init's "NoCloud" source reads its config from a small disk image attached to the VM. **The current VM was set up exactly this way** (cloud-init reports `nocloud` as its source), so this is proven on this host. The cloud-init config itself stays tiny: create the user, then fetch and run `bootstrap.sh`. Secrets are deliberately not part of bootstrap, so nothing has to stop and wait for input. See [Secrets](#secrets).

`bootstrap.sh` checks before every action ("is it already installed?", "is it already configured?"), so re-running it on a working box is safe.

### Update an existing box

```
chezmoi update     # git pull + apply
```

chezmoi's `run_onchange_` scripts embed a checksum of the list they install (Brewfile, mise config, bun globals). A script re-runs **only** when its list changed. A typical update just rewrites a few config files and finishes in seconds.

### Upgrade everything: `up`

Converging to the repo and upgrading versions are two different jobs. `chezmoi update` does the first. A single command, `up`, does both, so nothing gets forgotten. It is modelled on the `~/update.sh` that runs on the current VM, which has proved the approach.

Steps, in order:
1. `chezmoi update`: pull the repo and apply it, which also runs any changed install scripts
2. apt: update, upgrade and autoremove, keeping local edits to system config files
3. Homebrew: update and upgrade
4. mise: upgrade languages that track `latest`/`lts`, then prune unused versions
5. bun globals: upgrade, with a time limit (bun can stall on a registry connection)
6. Tools that update themselves (rung 5), each as its own step
7. Agent extras: Claude Code plugins and marketplaces, skills, agent-browser's Chrome, herdr agent integrations
8. Docker cleanup: old stopped containers, build cache and unused images. **Volumes are never touched**, so project data survives.

Rules:
- **One implementation, written in bash**, at `~/.local/bin/up`. Fish, bash, agents and the timer all call the same script.
- **A failed step doesn't stop the rest.** Every step runs. `up` prints versions before and after, a summary of failures, and notes for anything needing attention. It exits non-zero if anything failed.
- **Safe to re-run.** Running `up` twice in a row does nothing the second time.
- **Runs on a timer, but never disrupts work on its own.** A scheduled run upgrades packages but never reboots or restarts running services. When a reboot or restart is needed, it leaves a note. `up --restart` applies those changes, and only when run by hand.
- **Daily**, not hourly as on the current VM. Hourly costs more than it buys.

### Things installed by hand (drift)

Convergence means a tool installed by hand, and not added to the repo, is removed by the next `up`. Silently uninstalling something you just installed would be a bad surprise, so:

- **Install commands record themselves.** Fish wrappers for `brew install/uninstall` and `bun add -g/remove -g` also update the matching list in the local repo checkout. `mise use -g` already writes to its config file, which lives in the repo (see below).
- **Nothing commits or pushes automatically.** The change shows up as an uncommitted edit in the repo checkout. Experiments stay local until you decide to keep them.
- **`up` never removes anything without asking.** Before cleanup it lists anything installed but not in the repo and asks: add it to the repo, or remove it. Run unattended, it only reports.
- **`up` warns when the repo checkout has uncommitted or unpushed changes**, because other boxes can't see them.

### Files that apps rewrite themselves

Some config files are edited by the apps that own them. Examples: Claude Code's `settings.json` when plugins are enabled, mise's global config on `mise use -g`. If chezmoi wrote a copy of these, the next apply would overwrite the app's changes.

These files are instead **symlinked** to the repo checkout. The app's edits land directly in the repo and appear as uncommitted changes, just like the install wrappers above.

### Removal (convergence)

- **Homebrew:** `brew bundle cleanup --force` removes anything not in the Brewfile. It runs as part of the Brewfile script.
- **bun globals:** the script removes globals not on the list.
- **mise:** `mise prune` removes versions no config file references.
- **apt:** the base list is small and fixed. Removals are written as explicit steps in `bootstrap.sh`, not left to drift.
- **Config files:** removing a file from the repo stops chezmoi managing it. Deletions on the box use chezmoi's `.chezmoiremove`.

## Repo layout

```
dotfiles/
├── README.md
├── bootstrap.sh            # fresh-box entry point, idempotent
├── docs/
│   └── design.md           # this file
├── .chezmoiroot            # → home
└── home/                   # chezmoi source: mirrors $HOME
    ├── .chezmoiignore
    ├── .chezmoidata/       # package lists (Brewfile, bun globals, apt base)
    ├── run_onchange_*.sh.tmpl
    ├── dot_config/fish/
    ├── dot_config/mise/config.toml
    ├── dot_config/git/
    ├── dot_config/nvim/
    └── dot_claude/         # settings, CLAUDE.md, rules, skills, hooks
```

## Shell

- **fish** for interactive use, and set as the login shell.
- **Scripts stay bash.** Every script in this repo and in projects uses a `#!/usr/bin/env bash` shebang. Agents run their commands in bash regardless of the login shell.
- Shell setup order: Homebrew → mise → everything else. mise last means mise's language versions win.

## System config outside the home folder

chezmoi manages only the home folder. Some configuration lives outside it, and `bootstrap.sh` owns that, written idempotently: write the file only if it differs, then reload whatever uses it.

Carried forward from the current VM:
- **The firewall** (`/etc/nftables.conf`)
- **User services:** herdr, the Claude Code Remote Control servers (one per project), and the `up` timer. These are user-level systemd units, so chezmoi can manage the unit files. Enabling them is a `run_onchange` script.

**Accepted risk:** the user has passwordless sudo, so any agent on the box has root, just as with Docker below. The VM is the security boundary.

## Docker

- Docker Engine from Docker's own apt source. No Colima: that exists to run a Linux VM on macOS, and this is already Linux.
- **Accepted risk:** docker group membership is effectively root. Any agent on the box has root-level power. This is acceptable because the VM is the security boundary. Rootless Docker is the upgrade path if that changes.
- Devcontainers are a per-project choice, not part of the base.

## Secrets

- One 1Password vault for dev work ("Dev VM"), holding only what dev work needs.
- One **service account** with **read-only** access to that vault, and nothing else. Service accounts cannot reach Personal or Private vaults.
- **The token is typed in once per boot and never written to disk.** The first command that needs a secret prompts for it and keeps it in memory for the rest of that boot. A rebuild involves no secret at all until first use.
  - This protects the token at rest: in disk snapshots, in backups, and after a reboot. It does **not** hide the token from agents started in the same session, because they inherit it.
- Projects pull secrets at run time (`op run`, or `op://` references in templates). No `.env` files with real values on disk.
- Git access: a dedicated key or fine-grained token for the dev VM, scoped to the repos it needs. It is stored in the vault. Your personal SSH key is never placed on the box, and your laptop's SSH agent is never forwarded.
- **What 1Password does not do:** it doesn't hide a secret from an agent once the secret is injected into a process the agent runs. The real limit on damage is narrow scopes and easy revocation.

## Agent tooling

Carried forward (each gets a rung on the ladder during the build): Claude Code, codex, opencode, gemini, rtk, herdr and herdr-core, agent-browser, the pen.dev CLI, uv.

**beads is not carried forward.** It was a trial. Its remaining project tasks get exported before the current VM is decommissioned. The Claude Code plugin built around it (beads-superpowers) is dropped too, since it requires beads to be installed.

For Claude Code, the repo holds:
- settings, global instructions, rules, own skills and hooks
- the plugin and marketplace list. Plugins reinstall from it, so the plugin cache is never stored.

It never holds credentials, history, sessions, caches, or per-project memory.

## State

| What | Where it lives | Rebuild behavior |
|---|---|---|
| Code | Git remotes | Clone per project as needed |
| Secrets | 1Password vault | Pulled at run time |
| Config | This repo | Applied by chezmoi |
| Caches (bun, npm, Homebrew, mise downloads) | Box only | Rebuilt on demand, never backed up |
| beads databases | Current VM only | Not carried forward. Remaining tasks are exported before decommissioning |
| Agent memory | Box only | Backed up remotely before decommissioning; what carries over is decided then |
| Local databases (e.g. Postgres containers) | Box only | Treated as disposable dev data unless a project says otherwise |

## Not carried forward

- Rust and cargo. The only cargo-installed tool was difftastic, which moves to Homebrew. Projects that need Rust get it via mise.
- Extra browsers (Chrome, Brave, Edge, Opera, Vivaldi): leftovers from browser tooling.
- Project-specific environment variables in the shell config. These move to the project that needs them.
- `.dotnet`, `.kiro`, `.copilot`.
- beads, and the beads-superpowers Claude Code plugin.
- All caches.

## Decisions

- **chezmoi** manages config.
- **Setup is automatic** on first boot via cloud-init (NoCloud), already proven on this TrueNAS 25.10 host. The fallback is one command over SSH, and both paths run the same `bootstrap.sh`.
- **Versions:** the guarantee is that the right tools are present, not that versions match. Projects pin what matters through mise. Occasional breakage from a CLI tool upgrade is accepted.
- **`up`** is the single upgrade command, run daily on a timer and by hand.
- **The 1Password token is typed once per boot**, held in memory, and never written to disk.
- **Agent CLI install methods** follow the ladder and are settled per tool during the build.
- **Base OS:** Debian 13, matching the current VM.

## Open questions

None blocking. Creating a VM is documented step by step in [new-vm.md](new-vm.md).

## Testing

1. Build and iterate on the current VM. The repo is pushed to GitHub, never kept only locally.
2. A fresh, blank VM on the same isolated network segment is created by hand. This box gets SSH access to it, and no access to the hypervisor.
3. Bootstrap the fresh VM, record every gap, fix it in the repo, and repeat until clean.
4. Run the bootstrap a second time. It must change nothing.
5. Work on the new VM for a day or two. If nothing is missing, decommission the current VM.
6. After that, rebuild on a schedule so drift never accumulates.
