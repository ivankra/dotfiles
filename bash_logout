# ~/.bash_logout: executed by bash(1) when login shell exits.

# Clear when leaving a Linux console. Only there: as root, clear_console
# also clears ssh sessions.
if [ "$SHLVL" = 1 ]; then
  case $(tty 2>/dev/null) in
    /dev/tty[0-9]*)
      [ -x /usr/bin/clear_console ] && /usr/bin/clear_console -q ;;
  esac
fi

# vim: ft=sh
