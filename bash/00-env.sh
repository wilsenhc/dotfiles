# Shared environment for interactive shells and login sessions.
# The PATH additions are idempotent: .profile and .bashrc both source this.

_dotfiles_path_add() {
  case ":${PATH}:" in
    *":$1:"*) ;;
    *) PATH="$1:$PATH" ;;
  esac
}

_dotfiles_path_add "$HOME/.local/bin"
[ -d "$HOME/.bun/bin" ] && _dotfiles_path_add "$HOME/.bun/bin"
[ -d "$HOME/.opencode/bin" ] && _dotfiles_path_add "$HOME/.opencode/bin"
[ -d "$HOME/.config/composer/vendor/bin" ] && _dotfiles_path_add "$HOME/.config/composer/vendor/bin"
# lerd installs Go and Rust through mise, so its shims have to be on PATH for
# the shell to see them; lerd's own shims stay ahead of these.
[ -d "$HOME/.local/share/mise/shims" ] && _dotfiles_path_add "$HOME/.local/share/mise/shims"
[ -d "$HOME/.local/share/lerd/bin" ] && _dotfiles_path_add "$HOME/.local/share/lerd/bin"

export PAGER="${PAGER:-less}"
export LESS="${LESS:--R}"

# Ghostty's TERM has no terminfo entry on machines without Ghostty installed,
# which breaks clear, less, vim and anything else that reads terminfo.
if [ "${TERM-}" = xterm-ghostty ] && ! infocmp xterm-ghostty >/dev/null 2>&1; then
  export TERM=xterm-256color
fi

unset -f _dotfiles_path_add
