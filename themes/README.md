# Themes

Color themes shared by the editors and terminals. Each subdirectory is one theme
and provides the same set of files (see `FILES` in the `Makefile`),
plus a `setup.sh` for settings that can't be loaded from a file. Each theme's
`README.md` lists its sources and local tweaks.

The active theme is the `~/.config/theme` symlink.
App configs load their theme file from there, e.g. `~/.config/theme/kitty.conf`.

## Switching themes

```sh
~/.dotfiles/themes/<name>/setup.sh
```

A theme's `setup.sh` repoints `~/.config/theme` to itself, then applies
settings stored in dconf (gnome-terminal, guake, ptyxis).

The theme can also be switched as part of a full setup run:

```sh
~/.dotfiles/setup.sh --theme=<name>      # only repoints ~/.config/theme (works without a GUI)
~/.dotfiles/gui-setup.sh --theme=<name>  # runs the theme's setup.sh
```

## gnome-terminal and Ptyxis

Both keep their colors in dconf, so a theme's `setup.sh` applies them with a
shared helper:

- **gnome-terminal:** `gnome-terminal.sh [--only] <theme>/gnome-terminal.dconf`
  loads the theme's profile (fixed UUID in its `[:<uuid>]` section) on top of
  shared non-color settings, adds it to the profile list and makes it the
  default. Other themes' profiles stay in the menu unless `--only` is given.
- **Ptyxis:** `ptyxis.sh <palette-id> [<palette-file>]` sets the default
  profile's palette and forces Ptyxis' dark style (`interface-style`):
  otherwise it follows the desktop's light color-scheme and shows the
  palette's `[Light]` variant. A palette ID is the palette's file name without `.palette`,
  e.g. built-in `dracula` or `Tokyo Night Moon`. With `<palette-file>`
  (the theme's `ptyxis.palette`), it is first installed as
  `~/.local/share/org.gnome.Ptyxis/palettes/<palette-id>.palette`. Ptyxis only
  creates its default profile on first launch, so if none exists yet the helper
  creates it; otherwise the theme would be skipped on a fresh setup.

## Neovim and Vim

- **Scheme:** nvim has no theme file: it runs `:colorscheme` with the theme's
  directory name, e.g. `dracula-dark`, with `background=dark`. A new theme's
  directory must be named after an nvim colorscheme that comes from a plugin
  spec in `nvim/lua/plugins/colorscheme.lua` or from `nvim/colors/`. Vim sources
  the theme's `vim.vim`, which sets `background` and runs `:colorscheme`.
- **Options** (e.g. no italics) are set per scheme in
  `nvim/lua/plugins/colorscheme.lua` and `vim/plugin/colorscheme.vim`, so they
  apply however the scheme gets chosen.
- **Sticky `:colorscheme`:** the last `:colorscheme` (and `'background'`) is
  saved to `~/.local/state/nvim/colorscheme` (vim: `~/.local/state/vim/colorscheme`)
  and used instead of the theme's scheme at startup. Switching themes either
  way above deletes both files. You can also delete one by hand to go back to
  the theme.

## tmux

A theme's `tmux.conf` only sets the palette as `@thm_*` user options; the status
bar and the other styles built from it live in `../tmux.conf`. Every theme sets
all of these:

| Option | Used for |
| --- | --- |
| `@thm_base` | text on the session block |
| `@thm_surface` | current window background |
| `@thm_muted` | status bar text: other windows, directory, stats, time |
| `@thm_accent` | session block, current window number |
| `@thm_icon` | status-right icons: the accent mixed 65% over the background |
| `@thm_warn` | session block and current window number while the prefix is held; copy mode |
| `@thm_alert` | bell flag, synchronized panes |
| `@thm_info` | activity flag |
| `@thm_sel_bg`, `@thm_sel_fg` | copy-mode selection |
| `@thm_msg_bg`, `@thm_msg_fg` | messages, command prompt |
| `@thm_border`, `@thm_border_active` | pane borders |

## Maintenance

- `make lint`: check that every theme has all files and no broken symlinks.
- `make licenses`: regenerate each theme's `LICENSE` from the upstream links in its `README.md`.
