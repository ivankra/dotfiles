-- Completion with blink.cmp (0.10+), instead of nvim's built-in LSP.
-- Keys: Ctrl+Space open menu, Ctrl+N/P or arrows select, Ctrl+Y accept,
-- Ctrl+E close, Ctrl+B/F scroll docs. Ctrl+K show/hide signature.

return {
  {
    "saghen/blink.cmp",
    dev = true,
    cond = vim.fn.has("nvim-0.10") == 1,
    -- Not lazy-loaded: when loaded, it adds what it supports (snippets etc.)
    -- to every server's capabilities (0.11+), which has to happen before the
    -- first server starts. It loads its own parts on demand.
    lazy = false,
    init = function()
      vim.g.lsp_builtin_completion = false -- see lsp.lua
      -- Scrollbar thumb, drawn over the border (config below): border colors
      local function thumb_hl()
        local border = vim.api.nvim_get_hl(0, { name = "BlinkCmpMenuBorder", link = false })
        local fg = border.fg or vim.api.nvim_get_hl(0, { name = "FloatBorder", link = false }).fg
        vim.api.nvim_set_hl(0, "BlinkCmpScrollBarThumb", { fg = fg, bg = border.bg })
      end
      thumb_hl()
      vim.api.nvim_create_autocmd("ColorScheme", {
        group = vim.api.nvim_create_augroup("dotfiles_blink_thumb", { clear = true }),
        callback = thumb_hl,
      })
    end,
    config = function(_, opts)
      require("blink.cmp").setup(opts)
      -- Thin scrollbar thumb: a ┃ line, not a filled cell
      local scrollbar = require("blink.cmp.lib.window.scrollbar.win")
      local make_win = scrollbar._make_win
      if not make_win then -- private, renamed in a newer blink: a filled cell then
        return
      end
      scrollbar._make_win = function(self, geometry, hl_group)
        local win = make_win(self, geometry, hl_group)
        vim.api.nvim_buf_set_lines(self.buf, 0, -1, false, { "┃" })
        vim.wo[win].fillchars = "eob:┃"
        return win
      end
    end,
    opts = {
      -- The Lua fuzzy matcher, no binary: the prebuilt one comes from
      -- GitHub releases, with a checksum from the same release (nothing
      -- pins it). Without typo tolerance or frecency. "lua" skips the
      -- download code entirely (fuzzy/download/init.lua, ensure_downloaded),
      -- and unlike "prefer_rust" warns about nothing. download = false: in
      -- case the implementation is changed.
      fuzzy = {
        implementation = "lua",
        prebuilt_binaries = { download = vim.g.in_container },
      },
      cmdline = {
        -- 0.12+: nvim's own (autocmds.lua, wildtrigger)
        enabled = vim.fn.exists("*wildtrigger") == 0
      },
      keymap = {
        preset = "default",
        -- A page in the menu, like nvim's own popup menu (its own window,
        -- so not built in). 10: the menu's height (completion.menu.max_height).
        -- Stays on the first/last item instead of wrapping around.
        ["<PageUp>"] = {
          function(cmp)
            local idx = cmp.get_selected_item_idx()
            if idx == 1 then
              return true
            end
            return idx and cmp.select_prev({ count = 10 })
          end,
          "fallback",
        },
        ["<PageDown>"] = {
          function(cmp)
            if cmp.is_menu_visible() and cmp.get_selected_item_idx() == #cmp.get_items() then
              return true
            end
            return cmp.select_next({ count = 10 })
          end,
          "fallback",
        },
        -- Menu closed: open it with the first item inserted, like Vim's own
        -- <C-n> (a manual trigger: no minimum word length)
        ["<C-n>"] = { "select_next", "show_and_insert" },
        ["<C-p>"] = { "select_prev", "show_and_insert" },
        -- Up moves the cursor until Down went into the menu; from the first
        -- item, back to no selection
        ["<Up>"] = {
          function(cmp)
            return cmp.get_selected_item_idx() and cmp.select_prev()
          end,
          "fallback",
        },
        -- The preset's show/hide, but only where a server gives signatures:
        -- show_signature() takes the key in any buffer, so elsewhere Ctrl+K
        -- stays nvim's digraph key (Ctrl+K e : for ë)
        ["<C-k>"] = {
          function(cmp)
            if #vim.lsp.get_clients({ bufnr = 0, method = "textDocument/signatureHelp" }) > 0 then
              return cmp.show_signature()
            end
          end,
          "hide_signature",
          "fallback",
        },
      },
      appearance = {
        nerd_font_variant = "mono",
      },
      sources = {
        default = { "lsp", "path", "snippets", "buffer" },
        -- Words from open buffers only after 3 letters (less noise in
        -- prose), or right away with <C-Space> and after a server's trigger
        -- character (. -> ::)
        providers = {
          buffer = {
            min_keyword_length = function(ctx)
              local kind = ctx.trigger.initial_kind
              return (kind == "manual" or kind == "trigger_character") and 0 or 3
            end,
          },
        },
      },
      completion = {
        -- Nothing preselected: Enter is a new line. Ghost text previews the
        -- first item, <C-y> inserts it.
        list = { selection = { preselect = false } },
        ghost_text = { enabled = true, show_without_selection = true },
        documentation = { auto_show = true, auto_show_delay_ms = 200 },
        menu = {
          draw = {
            -- Labels of language server items in the code's colors
            treesitter = { "lsp" },
            -- Without a Nerd Font: the kind as text (Function, ...), not its icon
            columns = not vim.g.nerd_font and { { "label", "label_description", gap = 1 }, { "kind" } } or nil,
          },
        },
      },
      -- Border: 'winborder' (init.lua)
      signature = { enabled = true },
    },
  },
}
