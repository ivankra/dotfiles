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
      keymap = {
        preset = "default",
        -- A page in the menu, like nvim's own popup menu (its own window,
        -- so not built in). 10: the menu's height (completion.menu.max_height).
        ["<PageUp>"] = {
          function(cmp)
            return cmp.select_prev({ count = 10 })
          end,
          "fallback",
        },
        ["<PageDown>"] = {
          function(cmp)
            return cmp.select_next({ count = 10 })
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
      },
      completion = {
        documentation = { auto_show = true },
        menu = {
          -- No scrollbar: with a border, its thumb is drawn over the border
          scrollbar = false,
          -- Without a Nerd Font: the kind as text (Function, ...), not its icon
          draw = not vim.g.nerd_font and {
            columns = { { "label", "label_description", gap = 1 }, { "kind" } },
          } or nil,
        },
      },
      -- Border: 'winborder' (init.lua)
      signature = { enabled = true },
    },
  },
}
