#!/usr/bin/env bash
# Targets Linux and macOS (latest 1-2 releases, Apple Silicon, /bin/bash 3.2).
# Also sourced from ~/.xsessionrc and ~/.profile by dash, top part must stay POSIX.

export IPYTHONDIR="$HOME/.config/ipython"
export JUPYTER_CONFIG_DIR="$HOME/.config/jupyter"
export LANG=en_US.UTF-8  # also /var/lib/AccountsService/users/*, ~/.config/plasma-localerc
export LANGUAGE=en_US:en
export LC_COLLATE=C
export LC_MEASUREMENT=C  # metric
export LESS='-FRSXi'
export LESSHISTFILE=-
export PAGER=less

# macOS/homebrew {{{

# OSTYPE: bash, zsh; uname for others (dash)
case "${OSTYPE:-$(uname -s)}" in
  darwin*|Darwin)
    export BASH_SILENCE_DEPRECATION_WARNING=1  # /bin/bash: "default shell is now zsh"
    export HOMEBREW_NO_ANALYTICS=1
    export HOMEBREW_VERIFY_ATTESTATIONS=1      # check provenance via gh

    # Set HOMEBREW_PREFIX: ~/homebrew or /opt/homebrew,
    # whichever exists and is readable by the current user.
    # Setup:
    # sudo dseditgroup -o create homebrew
    # sudo dseditgroup -o edit -a "$USER" -t user homebrew
    # sudo chgrp -R homebrew /opt/homebrew && sudo chmod -R g+rwX,o-rwx /opt/homebrew
    if [ -n "${HOMEBREW_PREFIX:-}" ]; then  # already set
      :
    elif [ -d "$HOME/homebrew" ] && [ -r "$HOME/homebrew" ]; then
      export HOMEBREW_PREFIX="$HOME/homebrew"
    elif [ -d /opt/homebrew ] && [ -r /opt/homebrew ]; then
      export HOMEBREW_PREFIX=/opt/homebrew
    fi
    ;;
esac

# }}}

# Not bash/zsh: set up basic PATH with POSIX syntax and quit
if [ -z "${BASH_VERSION:-}${ZSH_VERSION:-}" ]; then
  for __dir in /bin /usr/bin /usr/local/bin \
               ${HOMEBREW_PREFIX:+"$HOMEBREW_PREFIX/sbin"} ${HOMEBREW_PREFIX:+"$HOMEBREW_PREFIX/bin"} \
               "$HOME/.dotfiles/bin" "$HOME/.iac/bin" "$HOME/.local/bin"; do
    case :$PATH: in
      *:"$__dir":*) ;;
      *) if [ -d "$__dir" ]; then PATH="$__dir:$PATH"; fi ;;
    esac
  done
  unset __dir

  # For X session environment
  if command -v nvim >/dev/null 2>&1; then
    export EDITOR=nvim
  else
    export EDITOR=vim
  fi
  export VISUAL=$EDITOR

  return
fi

if [[ -z "$GOPATH" ]]; then
  export GOPATH=~/.go
fi

if [[ -z "$GOROOT" ]]; then
  if [[ -d ~/.local/go ]]; then
    export GOROOT=~/.local/go
  elif [[ -d /usr/local/go ]]; then
    export GOROOT=/usr/local/go
  fi
fi

if [[ -z "$CUDA_ROOT$CUDA_PATH" && -d /usr/local/cuda ]]; then
  export CUDA_ROOT=/usr/local/cuda
  export CUDA_PATH=/usr/local/cuda
fi

if [[ -z "$CONDA_ROOT" ]]; then
  if [[ -x ~/.conda/bin/conda ]] && ! [[ ~/.conda/bin/conda -ef /opt/conda/bin/conda ]]; then
    export CONDA_ROOT=~/.conda
  elif [[ -x /opt/conda/bin/conda ]]; then
    export CONDA_ROOT=/opt/conda
  fi
fi

# Move dirs in $1 (a:b:c) to the front of PATH, in order (e.g. after macOS's
# path_helper), unless already in order behind others (e.g. an active venv).
__prepend_path() {
  local dir have='' rest='' dirs
  # One pass over PATH: bash splits it with read (no globbing of entries, so
  # no set -f), zsh has it split as $path.
  if [[ -n "$BASH_VERSION" ]]; then
    IFS=: read -ra dirs <<<"$PATH"
  else
    dirs=("${path[@]}")
  fi
  for dir in "${dirs[@]}"; do
    if [[ :$1: != *:"$dir":* ]]; then
      rest+=${rest:+:}$dir
    elif [[ :$have: != *:"$dir":* ]]; then
      have+=${have:+:}$dir
    fi
  done
  [[ "$have" == "$1" ]] || PATH=$1${rest:+:$rest}
}

# Set up PATH
__path=
for __dir in /bin /usr/bin /usr/local/bin \
             ${HOMEBREW_PREFIX:+"$HOMEBREW_PREFIX/sbin"} ${HOMEBREW_PREFIX:+"$HOMEBREW_PREFIX/bin"} \
             ${CUDA_ROOT:+"$CUDA_ROOT/bin"} ${CONDA_ROOT:+"$CONDA_ROOT/bin"} \
             ${GOROOT:+"$GOROOT/bin"} "$GOPATH/bin" \
             ~/.dotfiles/bin ~/.iac/bin ~/.local/bin; do
  if [[ -d "$__dir" && :$__path: != *:"$__dir":* ]]; then
    __path="$__dir${__path:+:$__path}"
  fi
done
# Skip in the common case, a nested shell: PATH already starts with these, in order.
if [[ :$PATH: != :"$__path":* ]]; then
  __prepend_path "$__path"
fi
unset __dir __path

# Search for editor after PATH setup
if command -v nvim >/dev/null 2>&1; then
  export EDITOR=nvim
else
  export EDITOR=vim
fi
export VISUAL=$EDITOR

# For programs that spawn $SHELL (vim, tmux, ...)
# Unset without a login, e.g. in containers
if [[ -n "$BASH_VERSION" ]]; then
  export SHELL="${SHELL:-$BASH}"
elif [[ -n "$ZSH_VERSION" ]]; then
  export SHELL="${SHELL:-$(command -v zsh)}"
fi

__BASHRC_EPILOGUE="unset __BASHRC_EPILOGUE; unset -f __prepend_path;"

if [[ $- != *i* || -z "$HOME" ]]; then
  # non interactive shell
  eval "$__BASHRC_EPILOGUE"
  return
fi

# No terminfo for $TERM, e.g. xterm-kitty or xterm-ghostty over plain ssh, or
# after sudo drops TERMINFO: fall back so vim, less, clear etc. work. Inside
# tmux/screen (also ssh from there), screen-256color, as tmux.conf does.
if [[ -n "$TERM" ]] && hash infocmp 2>/dev/null && ! infocmp "$TERM" >/dev/null 2>&1; then
  case "$TERM" in
    tmux*|screen*) export TERM=screen-256color ;;
    *) export TERM=xterm-256color ;;
  esac
fi

if [[ -n "$BASH_VERSION" ]]; then
  shopt -s checkhash checkwinsize no_empty_cmd_completion
  if [[ "${BASH_VERSINFO[0]}" -ge 4 ]]; then
    # globstar: ** matches files and dirs recursively
    # checkjobs: warn on exit with running/stopped jobs, exit if repeated
    shopt -s autocd checkjobs globstar
  fi
  # No flow control: Ctrl-S searches history forward instead of freezing
  # output (zshrc: NO_FLOW_CONTROL)
  if [[ -t 0 ]]; then
    stty -ixon
  fi
fi

# Aliases/functions
if [[ -f ~/.dotfiles/bashrc.aliases ]]; then
  source ~/.dotfiles/bashrc.aliases
fi

# Bash prompt
if [[ -n "$BASH_VERSION" && -f ~/.dotfiles/bashrc.prompt ]]; then
  source ~/.dotfiles/bashrc.prompt
fi

if [[ $UID == 0 ]]; then
  umask 027
fi

if ! [[ -d ~/.ssh/socket ]]; then
  mkdir -p ~/.ssh/socket >/dev/null 2>&1
  chmod 0700 ~/.ssh ~/.ssh/socket >/dev/null 2>&1
fi

# Bash history in ~/.history/bash.YYYYMM.
# Each command is appended right away but not read back by other shells.
# Run `h` to re-read history.
# Unset HISTFILE= or make ~/.history a file or read-only to disable history.
if [[ -n "$BASH_VERSION" ]]; then
  shopt -s cmdhist histappend histverify histreedit
  HISTCONTROL=ignoreboth
  HISTFILESIZE=-1
  HISTIGNORE='bg:fg:clear:ls:pwd:history:exit'
  HISTSIZE=100000
  HISTTIMEFORMAT='[%F %T] '

  # Load only what erasedups.py prints: the last 12 months, both shells' merged
  # by time, deduped. Without python: this month's of ours.
  __bashrc_history_load() {
    local files f
    files=$(~/.dotfiles/bin/erasedups.py) ||
      files=$HOME/.history/bash.$(date +%Y%m)
    while IFS= read -r f; do  # one per line: paths may have spaces
      if [[ -f "$f" ]]; then
        history -r "$f"
      fi
    done <<<"$files"
  }

  # Re-read history to sync with other shells; also fix terminal issues
  h() {
    if [[ -n "$HISTFILE" ]]; then
      history -a
      history -c
      __bashrc_history_load
    fi
    hash -r
    declare -F __reset_colorfgbg >/dev/null && __reset_colorfgbg
    declare -F __bashrc_fix_tty >/dev/null && __bashrc_fix_tty
  }

  # Before and after each command (bashrc.prompt). HISTFILE: this month's
  # file, also in a shell started in an earlier one (erasedups.py makes older
  # months' files read-only). Set from the first prompt: set in bashrc, bash
  # would load it too, after bashrc.
  __bashrc_history_append() {
    local month
    if [[ -n "$__bashrc_history_first" ||
          "$HISTFILE" == "$HOME"/.history/bash.?????? ]]; then
      if ((BASH_VERSINFO[0] * 100 + BASH_VERSINFO[1] >= 402)); then
        printf -v month '%(%Y%m)T' -1  # no fork
      else
        month=$(date +%Y%m)  # macOS's bash 3.2
      fi
      HISTFILE=$HOME/.history/bash.$month
      unset __bashrc_history_first
    fi
    if [[ -n "$HISTFILE" ]]; then
      history -a
    fi
  }

  # Once per shell: re-sourcing bashrc keeps the loaded history and HISTFILE
  if [[ -z "$__bashrc_history_loaded" ]]; then
    __bashrc_history_loaded=1
    if { [[ -d ~/.history ]] || mkdir -m 0700 ~/.history 2>/dev/null; } &&
       [[ -w ~/.history ]]; then
      __bashrc_history_load
      __bashrc_history_first=1
    fi
    HISTFILE=
  fi
fi

# Keep REPL histories in ~/.history/<name>
# Move the tool's default file there and point its env var at it, if any.
if { [[ -d ~/.history ]] || mkdir -m 0700 ~/.history 2>/dev/null; } &&
   [[ -w ~/.history ]]; then
  # dst can also be a symlink (e.g. to /dev/null, to keep no history): it's
  # never replaced, and a failed move stays quiet.
  __history_env() {
    local var="$1" src="$2" dst="$HOME/.history/$3"
    if [[ -L "$src" && ! -e "$src" ]]; then
      rm -f "$src"  # dangling symlink
    elif [[ -f "$src" && ! -L "$src" ]]; then
      if [[ ! -e "$dst" && ! -L "$dst" ]]; then
        mv "$src" "$dst" 2>/dev/null
      elif [[ -f "$dst" ]]; then
        cat "$src" >>"$dst" 2>/dev/null && rm -f "$src"
      fi
    fi
    # Only once dst exists: no env vars for tools never used here
    if [[ -n "$var" && -e "$dst" && ! -d "$dst" ]]; then
      export "$var=$dst"
    fi
  }
  # e.g. from macOS's /etc/zshrc; erasedups.py splits ~/.history/zsh into
  # zsh.YYYYMM, once, while there are none
  __history_env "" ~/.zsh_history zsh
  __history_env JULIA_HISTORY ~/.julia/logs/repl_history.jl julia
  __history_env MYSQL_HISTFILE ~/.mysql_history mysql
  __history_env NODE_REPL_HISTORY ~/.node_repl_history node
  __history_env PSQL_HISTORY ~/.psql_history psql
  __history_env PYTHON_HISTORY ~/.python_history python  # python 3.13+
  __history_env SQLITE_HISTORY ~/.sqlite_history sqlite
  unset -f __history_env
fi

if [[ -f ~/.lesshst || -f ~/.wget-hsts || -f ~/.xsel.log ]]; then
  rm -f ~/.lesshst ~/.wget-hsts ~/.xsel.log
fi

if [[ -z "$HIDPI" && -f "/run/user/$UID/dconf/user" ]]; then
  if [[ "$(dconf read /org/gnome/desktop/interface/scaling-factor 2>/dev/null)" == *2 ]]; then
    export HIDPI=1
  elif [[ "$(dconf read /org/gnome/desktop/interface/text-scaling-factor 2>/dev/null)" == 1.[2-9]* ]]; then
    export HIDPI=1
  else
    export HIDPI=0
  fi
fi

# Disabled for now: asking the terminal for its background can eat keys typed
# during startup. Assume dark unless the terminal (rxvt) or ssh provides it.
# To re-enable: uncomment, drop the COLORFGBG guess below.
#if [[ -f ~/.dotfiles/bin/colorfgbg ]]; then
#  source ~/.dotfiles/bin/colorfgbg
#fi
if [[ -z "$COLORFGBG" ]]; then
  export COLORFGBG="15;0"
fi

if [[ -z "$LS_COLORS" ]] && hash dircolors >/dev/null 2>&1; then
  eval "$(dircolors -b)"
fi

if [[ -n "$BASH_VERSION" ]]; then
  if [[ "$OSTYPE" == darwin* ]]; then
    # Homebrew bash-completion@2 needs bash 4.2+, v1 (bash-completion) for 3.2
    __p=$HOMEBREW_PREFIX  # empty without Homebrew (top of file)
    if [[ -z "$__p" ]]; then
      :
    elif (( BASH_VERSINFO[0] * 100 + BASH_VERSINFO[1] >= 402 )) &&
       [[ -f "$__p/etc/profile.d/bash_completion.sh" ]]; then
      source "$__p/etc/profile.d/bash_completion.sh"
    elif [[ -f "$__p/etc/bash_completion" ]]; then
      source "$__p/etc/bash_completion"
    fi
    # __git_ps1 for PS1, unless bash-completion loaded it
    if ! declare -F __git_ps1 >/dev/null; then
      for __f in ${__p:+"$__p/etc/bash_completion.d/git-prompt.sh"} \
                 /Library/Developer/CommandLineTools/usr/share/git-core/git-prompt.sh \
                 /Applications/Xcode.app/Contents/Developer/usr/share/git-core/git-prompt.sh; do
        if [[ -f "$__f" ]]; then
          source "$__f"
          break
        fi
      done
    fi
    unset __p __f
  elif [[ -f /usr/share/bash-completion/bash_completion ]]; then
    source /usr/share/bash-completion/bash_completion
  fi

  # fzf key bindings and completion: `fzf --bash` needs fzf 0.48+
  if hash fzf >/dev/null 2>&1 && __fzf_init=$(fzf --bash 2>/dev/null); then
    eval "$__fzf_init"
  else
    if [[ -f /usr/share/doc/fzf/examples/completion.bash ]]; then
      source /usr/share/doc/fzf/examples/completion.bash
    fi
    if [[ -f /usr/share/doc/fzf/examples/key-bindings.bash ]]; then
      source /usr/share/doc/fzf/examples/key-bindings.bash
    fi
  fi
  unset __fzf_init
fi

# bash-preexec, once per shell. Hooks are set up at the end of bashrc
# (__bashrc_hooks_setup), after other PROMPT_COMMAND entries.
if [[ -n "$BASH_VERSION" && -z "$__bashrc_prompt_installed" ]]; then
  if [[ -n "$VSCODE_SHELL_INTEGRATION" ]]; then
    # VS Code misreads commands with bash-preexec + HISTCONTROL=ignore*
    ATUIN_NO_BUILTIN_PREEXEC=1
  elif [[ -f ~/.dotfiles/third_party/bash-preexec/bash-preexec.sh ]]; then
    __bp_delay_install=1
    source ~/.dotfiles/third_party/bash-preexec/bash-preexec.sh
    unset __bp_delay_install
  fi

  if [[ -n "$bash_preexec_imported" ]]; then
    # Keep ignorespace
    __bp_adjust_histcontrol() { :; }

    # Command line, or "" if it didn't go into history (never a stale one)
    __bp_load_this_command_from_history() {
      local entry
      entry=$(LC_ALL=C HISTTIMEFORMAT='' builtin history 1)
      this_command=
      if [[ -n "$entry" && "$entry" != "$__bashrc_last_hist" ]]; then
        this_command=${entry#*[[:digit:]][* ] }
      fi
      return 0
    }

    # After ours, so its bundled bash-preexec stays disabled
    if [[ "$OSTYPE" == darwin* && "$TERM_PROGRAM" == iTerm.app ]]; then
      source ~/.dotfiles/iterm2/iterm2_shell_integration.bash
    fi
  fi
fi

# venv and conda don't add their own (env) to the prompt: bashrc.prompt and
# zshrc show it, also when activated after startup
export VIRTUAL_ENV_DISABLE_PROMPT=1
export CONDA_CHANGEPS1=false

if [[ -n "$CONDA_ROOT" && -f "$CONDA_ROOT/etc/profile.d/conda.sh" ]]; then
  true  # in case conda installer comments out below line causing syntax error
  source "$CONDA_ROOT/etc/profile.d/conda.sh"
fi

if [[ -d ~/.iac || -d ~/.keys ]] && hash npm >/dev/null 2>&1; then
  echo -e '\e[97;41mAction required: uninstall npm from workstation!\e[0m'
fi

if [[ -f ~/.iac/bashrc.local ]]; then
  source ~/.iac/bashrc.local
fi

if [[ -f ~/.bashrc.local ]]; then
  source ~/.bashrc.local
fi

eval "$__BASHRC_EPILOGUE"
