-- Dracula with local tweaks, loaded by wezterm.lua
-- Background #21222c
local wezterm = require 'wezterm'
local theme = dofile(wezterm.home_dir .. '/.dotfiles/themes/dracula/wezterm.lua')

local bg = '#21222c'
-- The title bar blends into the terminal; the active tab stands out in
-- dracula's active tab shade, hover sits between the two
local titlebar = bg
local active = '#3a3d4c'
local hover = '#2d303f'

theme.colors.background = bg
local frame = theme.window_frame
frame.border_left_color = bg
frame.border_right_color = bg
frame.border_bottom_color = bg
frame.active_titlebar_bg = titlebar
frame.inactive_titlebar_bg = titlebar
frame.button_bg = titlebar
frame.button_hover_bg = hover

local tab_bar = theme.colors.tab_bar
tab_bar.active_tab.bg_color = active
tab_bar.inactive_tab.bg_color = titlebar
tab_bar.new_tab.bg_color = titlebar
tab_bar.inactive_tab_hover.bg_color = hover
tab_bar.new_tab_hover.bg_color = hover
tab_bar.inactive_tab_edge = titlebar -- no divider: inactive tabs blend into the bar

-- Command palette (Ctrl+Shift+P) and char select (Ctrl+Shift+U) instead of
-- wezterm's defaults, in the active tab's shade to stand out from the terminal
theme.command_palette_bg_color = active
theme.command_palette_fg_color = frame.active_titlebar_fg
theme.char_select_bg_color = active
theme.char_select_fg_color = frame.active_titlebar_fg
return theme
