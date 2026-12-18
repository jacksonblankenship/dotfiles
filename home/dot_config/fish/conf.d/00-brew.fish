# Homebrew goes on PATH first: conf.d files run before config.fish, in
# alphabetical order. mise is activated later, in config.fish, so it always
# lands ahead of Homebrew.
if test -x /home/linuxbrew/.linuxbrew/bin/brew
    /home/linuxbrew/.linuxbrew/bin/brew shellenv fish | source
end
