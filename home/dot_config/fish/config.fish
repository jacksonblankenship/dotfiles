# PATH order, from lowest to highest priority:
#   system → Homebrew (conf.d/00-brew.fish) → ~/.local/bin and bun globals → mise
# mise comes last, so its language versions always win.

fish_add_path --global --move ~/.local/bin ~/.bun/bin

if status is-interactive
    set -g fish_greeting
    command -q mise; and mise activate fish | source
else
    # Non-interactive fish (scripts, agents) still needs the tools on PATH.
    command -q mise; and mise activate fish --shims | source
end
