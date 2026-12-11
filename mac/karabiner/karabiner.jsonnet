// Karabiner-Elements config: `make` here builds karabiner.json from this.

// Conditions

local external_keyboard = {
  type: 'device_unless',
  identifiers: [{ is_built_in_keyboard: true }],
};

local not_vm = {
  type: 'frontmost_application_unless',
  bundle_identifiers: [
    @'^com\.utmapp\.UTM$',
    @'^com\.vmware\.fusion$',
    @'^com\.parallels\.desktop\.console$',
  ],
};

local not_terminal = {
  type: 'frontmost_application_unless',
  bundle_identifiers: [
    @'^com\.mitchellh\.ghostty$',
    @'^com\.googlecode\.iterm2$',
    @'^com\.apple\.Terminal$',
    @'^com\.github\.wez\.wezterm$',
    @'^net\.kovidgoyal\.kitty$',
    @'^org\.alacritty$',
  ],
};

local var_if(name, value) = { type: 'variable_if', name: name, value: value };

// Events

local key(code, modifiers=[]) = {
  key_code: code,
  [if modifiers != [] then 'modifiers']: modifiers,
};

local from(code, mandatory=[], optional=[]) = {
  key_code: code,
  [if mandatory != [] || optional != [] then 'modifiers']: {
    [if mandatory != [] then 'mandatory']: mandatory,
    [if optional != [] then 'optional']: optional,
  },
};

local set_var(name, value) = { set_variable: { name: name, value: value } };

local basic(event, to, conditions=[]) = {
  type: 'basic',
  from: event,
  to: to,
  [if conditions != [] then 'conditions']: conditions,
};

// Rules

// Win+arrow tiling, as Cinnamon's push-tile, with muffin's table (below).
// win_tile tracks the tile mode; macOS can't report it, so it resets on Win up.
// https://github.com/linuxmint/muffin/blob/b744724/src/core/keybindings.c#L3545-L3651
// Sends macOS Move & Resize: Fn-Ctrl-arrows/F/R, Ctrl-Opt-Cmd-U/I/J/K (quarters).
// The quarter shortcuts are custom, set in mac/defaults.sh.
local cinnamon_tiling_keys(conditions) =
  local fn_ctrl(code) = key(code, ['fn', 'left_control']);
  local ctrl_opt_cmd(code) = key(code, ['left_control', 'left_option', 'left_command']);
  local tile = {
    none: fn_ctrl('r'),  // Return to Previous Size
    max: fn_ctrl('f'),  // Fill
    left: fn_ctrl('left_arrow'),
    right: fn_ctrl('right_arrow'),
    top: fn_ctrl('up_arrow'),
    bottom: fn_ctrl('down_arrow'),
    top_left: ctrl_opt_cmd('u'),
    top_right: ctrl_opt_cmd('i'),
    bottom_left: ctrl_opt_cmd('j'),
    bottom_right: ctrl_opt_cmd('k'),
  };

  // get_new_tile_mode(): mode -> modes after Win+Left, Right, Up, Down.
  local arrows = ['left_arrow', 'right_arrow', 'up_arrow', 'down_arrow'];
  local next = {
    none: ['left', 'right', 'top', 'bottom'],
    max: ['left', 'right', 'top', 'top'],
    left: ['left', 'none', 'top_left', 'bottom_left'],
    right: ['none', 'right', 'top_right', 'bottom_right'],
    top: ['top_left', 'top_right', 'max', 'none'],
    bottom: ['bottom_left', 'bottom_right', 'none', 'bottom'],
    top_left: ['top_left', 'top', 'top_left', 'left'],
    bottom_left: ['bottom_left', 'bottom', 'left', 'bottom_left'],
    top_right: ['top', 'top_right', 'top_right', 'right'],
    bottom_right: ['bottom', 'bottom_right', 'right', 'bottom_right'],
  };

  // none last: it matches any mode, and win_tile unset (0).
  local modes = [mode for mode in std.objectFields(next) if mode != 'none'] + ['none'];
  local push(i, mode) = basic(
    from(arrows[i], mandatory=['command']),
    [tile[next[mode][i]], set_var('win_tile', next[mode][i])],
    (if mode == 'none' then [] else [var_if('win_tile', mode)]) + conditions,
  );

  // Releasing Win, on any keyboard and in any app, forgets the mode.
  local release(cmd) = basic(from(cmd, optional=['any']), [key(cmd)]) + {
    to_after_key_up: [set_var('win_tile', 'none')],
  };

  {
    description: 'Cinnamon-style quarters/halves window tiling keys',
    manipulators:
      [push(i, mode) for i in std.range(0, std.length(arrows) - 1) for mode in modes]
      + [release('left_command'), release('right_command')],
  };

// PC-style editing keys. Shift passes through, to select.
local pc_editing_keys(conditions) =
  local pc(from_key, to, mod, ctrl=false) = basic(
    from(from_key, mandatory=if ctrl then ['control'] else [], optional=['shift']),
    [key(to, [mod])],
    conditions,
  );

  {
    description: 'PC-style editing keys',
    manipulators: [
      pc('home', 'left_arrow', 'command'),
      pc('end', 'right_arrow', 'command'),
      pc('home', 'up_arrow', 'command', ctrl=true),
      pc('end', 'down_arrow', 'command', ctrl=true),
      pc('left_arrow', 'left_arrow', 'option', ctrl=true),
      pc('right_arrow', 'right_arrow', 'option', ctrl=true),
      pc('delete_or_backspace', 'delete_or_backspace', 'option', ctrl=true),
      pc('delete_forward', 'delete_forward', 'option', ctrl=true),
    ],
  };

// Ctrl+Alt+T shortcut to open a terminal
local terminal_key(conditions) =
  local quote(s) = "'%s'" % std.strReplace(s, "'", "'\\''");
  local osascript(lines) = std.join(' ', ['osascript'] + ['-e ' + quote(line) for line in lines]);
  local new_window = osascript([
    'tell application "Ghostty"',
    'new window with configuration (new surface configuration)',
    'activate',
    'end tell',
  ]);

  {
    description: 'Ctrl+Alt+T: open a terminal',
    manipulators: [
      basic(
        from('t', mandatory=['control', 'option']),
        [{ shell_command: 'if pgrep -xq ghostty; then %s; else open -a Ghostty; fi' % new_window }],
        conditions,
      ),
    ],
  };

{
  global: { check_for_updates: false },
  profiles: [{
    name: 'Default profile',
    selected: true,
    virtual_hid_keyboard: { keyboard_type_v2: 'ansi' },
    complex_modifications: {
      rules: [
        cinnamon_tiling_keys([external_keyboard, not_vm]),
        pc_editing_keys([external_keyboard, not_terminal, not_vm]),
        terminal_key([not_vm]),
      ],
    },
  }],
}
