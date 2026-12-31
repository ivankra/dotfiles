local wezterm = require 'wezterm'
local config = wezterm.config_builder()
local is_mac = wezterm.target_triple:find('darwin') ~= nil

config.audible_bell = 'Disabled'
config.check_for_updates = false
config.default_cursor_style = 'SteadyBlock'
config.initial_cols = 120
config.initial_rows = 40
config.scrollback_lines = 1000000

-- Skip shell integration (/etc/profile.d/wezterm.sh), bashrc does it better
config.set_environment_variables = { WEZTERM_SHELL_SKIP_ALL = '1' }

-- Theme and styling {{{

-- Apply current theme from ~/.dotfiles/themes/
local theme_file = wezterm.home_dir .. '/.config/theme/wezterm.lua'
wezterm.add_to_config_reload_watch_list(theme_file)
local ok, theme = pcall(dofile, theme_file)
if not ok then
  wezterm.log_error('Failed to load ' .. theme_file .. ': ' .. tostring(theme))
  theme = {}
end

for k, v in pairs(theme) do
  config[k] = v
end

config.window_frame = config.window_frame or {}
config.window_frame.border_left_width = '2px'
config.window_frame.border_right_width = '2px'
config.window_frame.border_bottom_height = '2px'

config.font = wezterm.font('Iosevka', { weight = 'Medium' })
if is_mac then
  config.font_size = 14.0
  config.window_frame.font = wezterm.font_with_fallback({ 'SF Pro Text', 'Helvetica Neue' })
  config.window_frame.font_size = 13.0
else
  config.font_size = 12.0
  config.window_frame.font = wezterm.font('Noto Sans')
  config.window_frame.font_size = 9.0
end

config.adjust_window_size_when_changing_font_size = false
config.use_resize_increments = true
config.show_tab_index_in_tab_bar = false
config.tab_max_width = 80
config.window_decorations = 'INTEGRATED_BUTTONS|RESIZE'
config.window_padding = { left = '2px', right = '2px', top = '12px', bottom = '2px' }

if not is_mac then
  config.integrated_title_button_style = 'Gnome'
end

-- }}}

-- Gnome-style fancy tab bar (ivankra/wezterm t/31-gnome-tabs) {{{

local gnome_tabs = not is_mac and pcall(function()
  config.fancy_tab_bar_style = 'Gnome'
end)

local frame = config.window_frame
if gnome_tabs and frame.active_titlebar_bg and frame.active_titlebar_fg then
  local bar, fg = frame.active_titlebar_bg, frame.active_titlebar_fg
  local b = { wezterm.color.parse(bar):srgba_u8() }
  local f = { wezterm.color.parse(fg):srgba_u8() }
  local function shade(alpha)
    local c = {}
    for i = 1, 3 do
      c[i] = math.floor(b[i] + (f[i] - b[i]) * alpha + 0.5)
    end
    return string.format('#%02x%02x%02x', c[1], c[2], c[3])
  end

  config.colors = config.colors or {}
  config.colors.tab_bar = config.colors.tab_bar or {}
  local tab_bar = config.colors.tab_bar
  tab_bar.active_tab = { bg_color = shade(0.1), fg_color = fg }
  tab_bar.inactive_tab = { bg_color = bar, fg_color = fg }
  tab_bar.inactive_tab_hover = { bg_color = shade(0.07), fg_color = fg }
  tab_bar.new_tab = { bg_color = bar, fg_color = fg }
  tab_bar.new_tab_hover = { bg_color = shade(0.07), fg_color = fg }
  tab_bar.inactive_tab_edge = shade(0.1) -- separators between tabs
end

-- }}}

-- Key bindings {{{

-- Bind key+mods to action when cond(window, pane) holds, else pass the key
-- through to the app (like ghostty's performable: prefix), or send fallback
local function bind_or_send(key, mods, cond, action, fallback)
  fallback = fallback or wezterm.action.SendKey { key = key, mods = mods }
  return {
    key = key,
    mods = mods,
    action = wezterm.action_callback(function(window, pane)
      window:perform_action(cond(window, pane) and action or fallback, pane)
    end),
  }
end

local function many_tabs(window) return #window:mux_window():tabs() > 1 end
local function not_alt_screen(_, pane) return not pane:is_alt_screen_active() end
-- Whether the active tab has a pane that way (or the opposite way, if given)
local function has_pane(dir, opp)
  return function(window)
    local tab = window:active_tab()
    return tab:get_pane_direction(dir) ~= nil or (opp ~= nil and tab:get_pane_direction(opp) ~= nil)
  end
end
local function zoomed(window)
  for _, p in ipairs(window:active_tab():panes_with_info()) do
    if p.is_zoomed then return true end
  end
  return false
end

local split_right = wezterm.action.SplitHorizontal { domain = 'CurrentPaneDomain' }
local split_down = wezterm.action.SplitVertical { domain = 'CurrentPaneDomain' }

-- New tab next to the current one (as in Ghostty), not at the end; in the
-- current pane's domain and directory, like the default SpawnTab
local spawn_tab_next = wezterm.action_callback(function(window, pane)
  local mux_window = window:mux_window()
  local index = 0
  for _, t in ipairs(mux_window:tabs_with_info()) do
    if t.is_active then index = t.index end
  end
  local cwd = pane:get_current_working_dir()  -- Url object, or nil if unknown
  local tab = mux_window:spawn_tab {
    cwd = cwd and cwd.file_path,
    domain = { DomainName = pane:get_domain_name() },
  }
  tab:activate()
  window:perform_action(wezterm.action.MoveTab(index + 1), tab:active_pane())
end)

config.keys = {
  { key = 't', mods = 'CTRL|SHIFT', action = spawn_tab_next },
  { key = 'T', mods = 'CTRL|SHIFT', action = spawn_tab_next },
  { key = 't', mods = 'SUPER', action = spawn_tab_next },
  -- Ctrl+PgUp/PgDn switch tabs, but reach the app when there's only one tab
  bind_or_send('PageUp', 'CTRL', many_tabs, wezterm.action.ActivateTabRelative(-1)),
  bind_or_send('PageDown', 'CTRL', many_tabs, wezterm.action.ActivateTabRelative(1)),
  -- Ctrl+Shift+PgUp/PgDn move tabs (the default), but reach the app when
  -- there's only one tab (nvim moves its tab/buffer: vim/plugin/vscode.vim)
  bind_or_send('PageUp', 'CTRL|SHIFT', many_tabs, wezterm.action.MoveTabRelative(-1)),
  bind_or_send('PageDown', 'CTRL|SHIFT', many_tabs, wezterm.action.MoveTabRelative(1)),
  -- Shift+PgUp/PgDn scroll wezterm's scrollback (the default), but reach
  -- full-screen apps (alt screen: nvim, less...) which have no scrollback there
  bind_or_send('PageUp', 'SHIFT', not_alt_screen, wezterm.action.ScrollByPage(-1)),
  bind_or_send('PageDown', 'SHIFT', not_alt_screen, wezterm.action.ScrollByPage(1)),
  -- F11 toggles fullscreen instead of Alt+Enter
  { key = 'F11', action = wezterm.action.ToggleFullScreen },
  { key = 'Enter', mods = 'ALT', action = wezterm.action.DisableDefaultAssignment },
  -- Splits as in Ghostty (Linux defaults): Ctrl+Shift+O right, Ctrl+Shift+E down
  { key = 'o', mods = 'CTRL|SHIFT', action = split_right },
  { key = 'e', mods = 'CTRL|SHIFT', action = split_down },
  -- and as in tmux.conf/ghostty.conf: Ctrl+Shift+| right, Ctrl+Shift+- down
  -- (replaces zoom out, still on Ctrl+-)
  { key = '|', mods = 'CTRL|SHIFT', action = split_right },
  { key = '_', mods = 'CTRL|SHIFT', action = split_down },
}

-- Ctrl+Shift+arrows: go to the split that way
-- Super+Ctrl+Shift+arrows: resize if a split is on that axis and not zoomed,
-- else send \e[1;14X as Ghostty does (WezTerm drops Super) on to tmux/vim/nvim
-- ipairs: action_callback ids must match across loads.
for _, d in ipairs({ { 'Left', 'Right', 'D' }, { 'Right', 'Left', 'C' }, { 'Up', 'Down', 'A' }, { 'Down', 'Up', 'B' } }) do
  local dir, opp, csi = d[1], d[2], d[3]
  table.insert(config.keys, bind_or_send(dir .. 'Arrow', 'CTRL|SHIFT', has_pane(dir),
    wezterm.action.ActivatePaneDirection(dir)))
  local has_split = has_pane(dir, opp)
  table.insert(config.keys, bind_or_send(dir .. 'Arrow', 'SUPER|CTRL|SHIFT',
    function(window) return has_split(window) and not zoomed(window) end,
    wezterm.action.AdjustPaneSize { dir, 3 },
    wezterm.action.SendString('\x1b[1;14' .. csi)))
end

-- macOS: also Ghostty/iTerm2's Cmd+D right, Cmd+Shift+D down
if is_mac then
  table.insert(config.keys, { key = 'd', mods = 'SUPER', action = split_right })
  table.insert(config.keys, { key = 'd', mods = 'SUPER|SHIFT', action = split_down })
end

-- }}}

-- Open links with Ctrl+click only {{{
local left_up = { Up = { streak = 1, button = 'Left' } }
config.mouse_bindings = {
  { event = left_up, mods = 'NONE', action = wezterm.action.CompleteSelection 'PrimarySelection' },
  { event = left_up, mods = 'CTRL', action = wezterm.action.OpenLinkAtMouseCursor },
  -- Swallow the press so programs with mouse reporting (e.g. nvim) don't see it
  { event = { Down = { streak = 1, button = 'Left' } }, mods = 'CTRL', action = wezterm.action.Nop },
}
-- }}}

return config
