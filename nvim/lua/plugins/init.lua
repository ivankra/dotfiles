local markdown_fts = { "markdown", "norg", "rmd", "org", "codecompanion" }

-- nvim 0.12+'s optional plugin (:packadd name): its dir, and whether it's there
local function nvim_opt_plugin(name)
  local dir = vim.env.VIMRUNTIME .. "/pack/dist/opt/" .. name
  return dir, vim.fn.has("nvim-0.12") == 1 and vim.fn.isdirectory(dir) == 1
end
local difftool_dir, has_difftool = nvim_opt_plugin("nvim.difftool")
local undotree_dir, has_undotree = nvim_opt_plugin("nvim.undotree")

return {
  -- mini.nvim: icons (Nerd Font, else letters), surround (sa/sd/sr...),
  -- text objects (a/i + q quotes, b brackets, f calls, a arguments, t tags),
  -- auto-closing pairs. Not its bufremove: the patched one below.
  {
    "nvim-mini/mini.nvim",
    dev = true,
    event = "VeryLazy",
    config = function()
      if vim.g.icons_plugin == "nvim-mini/mini.nvim" then
        local icons = require("mini.icons")
        -- C/C++, YAML, CSS: devicons' glyphs (mini.icons' colors). Filetypes
        -- cover their extensions (.cc, .cxx, .yml etc.)
        local opts = {
          style = vim.g.nerd_font and "glyph" or "ascii",
          filetype = {
            c = { glyph = "" },
            cpp = { glyph = "" },
            css = { glyph = "" },
            yaml = { glyph = "" },
            -- Jsonnet (.jsonnet, .libsonnet): json's glyph, not its own
            jsonnet = { glyph = "󰘦" },
            -- ```console code blocks (render-markdown looks the language up
            -- as a filetype): devicons' terminal, sh's color
            console = { glyph = "", hl = "MiniIconsGrey" },
          },
          extension = {
            h = { glyph = "" },
            hh = { glyph = "" },
            hpp = { glyph = "" },
            hxx = { glyph = "" },
            -- No filetype, so no icon: devicons' (colors: mini.icons' .wat, .ts)
            wasm = { glyph = "", hl = "MiniIconsPurple" },
            mdx = { glyph = "", hl = "MiniIconsAzure" },
          },
        }
        icons.setup(opts)
        -- README.md, CHANGELOG.md etc.: the plain .md icon, not their own
        local glyph, hl = icons.get("extension", "md")
        local md_files = {}
        for _, name in ipairs(icons.list("file")) do
          if name:match("%.md$") then
            md_files[name] = { glyph = glyph, hl = hl }
          end
        end
        icons.setup(vim.tbl_deep_extend("force", opts, { file = md_files }))
      end
      require("mini.surround").setup()
      -- No an/in ("next" variants): keeps nvim 0.12's an/in (select node)
      require("mini.ai").setup({ mappings = { around_next = "", inside_next = "" } })
      require("mini.pairs").setup()
    end,
    init = function()
      if vim.g.icons_plugin == "nvim-mini/mini.nvim" then
        package.preload["nvim-web-devicons"] = function()
          require("mini.icons").mock_nvim_web_devicons()
          return package.loaded["nvim-web-devicons"]
        end
      end
    end,
  },

  -- Delete buffers while preserving window layout. Vendored with patches.
  {
    "nvim-mini/mini.bufremove",
    dev = true,
    cmd = { "Bd" },
    keys = {
      { "<leader>bd", "<cmd>Bd<cr>", desc = "Delete buffer" },
      { "<C-Q>", "<cmd>Bd<cr>", desc = "Delete buffer" },
    },
    opts = {},
    config = function(_, opts)
      local bufremove = require("mini.bufremove")
      bufremove.setup(opts)

      -- Like :bd: no args = current buffer, else buffer numbers and/or names
      -- (escape spaces in names with a backslash, as for :bd)
      vim.api.nvim_create_user_command("Bd", function(cmd_opts)
        local bufs = {}
        for _, arg in ipairs(#cmd_opts.fargs > 0 and cmd_opts.fargs or { "%" }) do
          local buf = arg:match("^%d+$") and tonumber(arg) or vim.fn.bufnr(arg)
          if buf > 0 and vim.api.nvim_buf_is_valid(buf) then
            table.insert(bufs, buf)
          else
            vim.notify("E94: No matching buffer for " .. arg, vim.log.levels.ERROR)
          end
        end
        bufremove.delete(bufs, cmd_opts.bang)
      end, { bang = true, nargs = "*", complete = "buffer", desc = "Delete buffer via mini.bufremove" })
    end,
    init = function()
      -- The patched copy, not mini.nvim's same-named lua/mini/bufremove.lua
      package.preload["mini.bufremove"] = function()
        return dofile(vim.g.dotfiles .. "/third_party/mini.bufremove/lua/mini/bufremove.lua")
      end
      -- Also covers `bd!`: typing `!` already expands `bd` to `Bd`
      vim.cmd([[cabbr <expr> bd (getcmdtype() == ':' && getcmdline() ==# 'bd') ? 'Bd' : 'bd']])
    end,
  },

  -- Auto-close oldest unedited buffers past `threshold`. Editing pins a buffer.
  {
    "axkirillov/hbac.nvim",
    dev = true,
    lazy = false,
    keys = {
      { "<leader>bp", "<cmd>Hbac toggle_pin<cr>", desc = "Pin buffer (don't auto-close)" },
    },
    opts = {
      threshold = 5,
      -- :bdelete, not the default wipeout: keeps marks/jumplist for <C-o>
      close_command = function(bufnr)
        pcall(vim.cmd, "bdelete " .. bufnr)
      end,
    },
  },

  -- Reload unmodified buffers as soon as their files change on disk (fs
  -- watchers on the files' dirs). Built into nvim 0.13 (neovim#37971).
  -- TODO: once on nvim 0.13+, drop this and modules/hotreload.nvim; check the
  -- built-in watcher works and plugin/autocmds.lua's checktime still fits.
  {
    "diogo464/hotreload.nvim",
    dev = true,
    lazy = false,
    cond = vim.fn.has("nvim-0.10") == 1 and vim.fn.has("nvim-0.13") == 0,
    opts = {},
  },

  -- Modern take on vidir, editable file explorer buffers
  {
    "stevearc/oil.nvim",
    dev = true,
    cond = vim.fn.has("nvim-0.10") == 1,
    -- Not lazy: oil replaces netrw for `nvim <dir>`, so it must load at startup
    lazy = false,
    keys = {
      { "-", "<cmd>Oil<cr>", desc = "Open parent directory (oil)" },
    },
    opts = {
      columns = { "icon", "permissions", "size", "mtime" },
    },
  },

  -- Fuzzy search
  {
    "nvim-telescope/telescope.nvim",
    dev = true,
    cond = vim.fn.has("nvim-0.11") == 1,
    cmd = "Telescope",
    dependencies = { "nvim-lua/plenary.nvim" },
    -- Use telescope's dropdown for vim.ui.select() (numbered list picker, :LspInstall, ...)
    init = function()
      vim.ui.select = function(items, opts, on_choice)
        opts = opts or {}
        local format = opts.format_item or tostring
        local actions = require("telescope.actions")
        local results = {}
        for i, item in ipairs(items) do
          results[i] = { i, item }
        end
        local chosen = false -- else on_choice(nil) on close, as the spec says
        require("telescope.pickers")
          .new(require("telescope.themes").get_dropdown(), {
            prompt_title = (opts.prompt or "Select"):gsub(":%s*$", ""),
            finder = require("telescope.finders").new_table({
              results = results,
              entry_maker = function(result)
                local text = format(result[2])
                return { value = result, display = result[1] .. ". " .. text, ordinal = text }
              end,
            }),
            sorter = require("telescope.config").values.generic_sorter({}),
            attach_mappings = function(prompt_bufnr)
              actions.select_default:replace(function()
                local entry = require("telescope.actions.state").get_selected_entry()
                chosen = entry ~= nil
                actions.close(prompt_bufnr)
                if entry then
                  on_choice(entry.value[2], entry.value[1])
                end
              end)
              actions.close:enhance({
                post = function()
                  if not chosen then
                    chosen = true
                    on_choice(nil, nil)
                  end
                end,
              })
              return true
            end,
          })
          :find()
      end
    end,
    keys = {
      { "<leader>ff", "<cmd>Telescope find_files<cr>", desc = "Find Files" },
      { "<leader>fr", "<cmd>Telescope oldfiles<cr>", desc = "Recent Files" },
      { "<leader>fg", "<cmd>Telescope live_grep<cr>", desc = "Live Grep" },
      { "<leader>fb", "<cmd>Telescope buffers<cr>", desc = "Buffers" },
      { "<leader>fh", "<cmd>Telescope help_tags<cr>", desc = "Help Tags" },
      { "<leader>fk", "<cmd>Telescope keymaps<cr>", desc = "Keymaps" },
      { "<leader>fc", "<cmd>Telescope commands<cr>", desc = "Commands" },
      { "<leader>fd", "<cmd>Telescope diagnostics<cr>", desc = "Diagnostics" },
      { "<leader>fs", "<cmd>Telescope lsp_document_symbols<cr>", desc = "Document Symbols" },
    },
  },

  -- Key bindings popup
  {
    "folke/which-key.nvim",
    dev = true,
    event = "VeryLazy",
    dependencies = { vim.g.icons_plugin },
    opts = {
      preset = "helix", -- show floating window at the right
      icons = { mappings = vim.g.nerd_font }, -- keymaps' icons
      spec = {
        { "<leader>b", group = "buffer" },
        { "<leader>c", group = "code" },
        { "<leader>f", group = "file/find" },
        { "<leader>u", group = "ui" },
        { "<leader>g", group = "git" },
        { "<leader>gh", group = "hunks" },
        { "<leader>x", group = "diagnostics/quickfix" },
      },
    },
    keys = {
      { "<leader>?", "<cmd>WhichKey<cr>", desc = "Show all keymaps" },
    },
  },

  -- Completion with blink.cmp (0.10+), instead of nvim's built-in LSP.
  -- Keys: Ctrl+Space open menu, Ctrl+N/P or arrows select, Ctrl+Y accept,
  -- Ctrl+E close, Ctrl+B/F scroll docs. Ctrl+K show/hide signature.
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

  -- Visual git integration: highlight changed lines, blame, stage hunks
  {
    "lewis6991/gitsigns.nvim",
    dev = true,
    cond = vim.fn.has("nvim-0.12") == 1,
    event = "VimEnter",
    opts = {
      signcolumn = true, -- the default; see plugin/statuscolumn.lua
      -- Without a Nerd Font: gitsigns' default delete signs (▁ ▔)
      signs = {
        -- add = { text = "▎" },
        -- change = { text = "▎" },
        -- changedelete = { text = "▎" },
        -- untracked = { text = "▎" },
        delete = vim.g.nerd_font and { text = "" } or nil,
        topdelete = vim.g.nerd_font and { text = "" } or nil,
      },
      signs_staged = {
        -- add = { text = "▎" },
        -- change = { text = "▎" },
        -- changedelete = { text = "▎" },
        delete = vim.g.nerd_font and { text = "" } or nil,
        topdelete = vim.g.nerd_font and { text = "" } or nil,
      },
      -- lazy.nvim passes this table to gitsigns.setup(); keep callback here
      -- so gitsigns actually receives and runs it for attached buffers.
      on_attach = function(buffer)
        if vim.bo[buffer].filetype == "bigfile" then
          return false
        end
        local gs = package.loaded.gitsigns

        local function map(mode, l, r, desc)
          vim.keymap.set(mode, l, r, { buffer = buffer, desc = desc, silent = true })
        end

        map("n", "]h", function()
          if vim.wo.diff then
            vim.cmd.normal({ "]c", bang = true })
          else
            gs.nav_hunk("next")
          end
        end, "Next Hunk")
        map("n", "[h", function()
          if vim.wo.diff then
            vim.cmd.normal({ "[c", bang = true })
          else
            gs.nav_hunk("prev")
          end
        end, "Prev Hunk")
        map("n", "]H", function()
          gs.nav_hunk("last")
        end, "Last Hunk")
        map("n", "[H", function()
          gs.nav_hunk("first")
        end, "First Hunk")
        map("n", "<leader>ghs", gs.stage_hunk, "Stage/Unstage Hunk")
        map("n", "<leader>ghr", gs.reset_hunk, "Reset Hunk")
        map("x", "<leader>ghs", ":Gitsigns stage_hunk<CR>", "Stage/Unstage Hunk")
        map("x", "<leader>ghr", ":Gitsigns reset_hunk<CR>", "Reset Hunk")
        map("n", "<leader>ghS", gs.stage_buffer, "Stage Buffer")
        map("n", "<leader>ghR", gs.reset_buffer, "Reset Buffer")
        map("n", "<leader>ghp", gs.preview_hunk_inline, "Preview Hunk Inline")
        map("n", "<leader>ghb", function()
          gs.blame_line({ full = true })
        end, "Blame Line")
        map("n", "<leader>ghB", function()
          gs.blame()
        end, "Blame Buffer")
        map("n", "<leader>ghd", gs.diffthis, "Diff This")
        map("n", "<leader>ghD", function()
          gs.diffthis("~")
        end, "Diff This ~")
        map({ "o", "x" }, "ih", gs.select_hunk, "GitSigns Select Hunk")
      end,
    },
  },

  -- vim-fugitive: classic vim git plugin
  -- :G/:Git command with the same interface as CLI git
  { "tpope/vim-fugitive", dev = true },

  -- Diff and history views in a tab: changed files beside the diff.
  -- q or the key again closes.
  {
    "sindrets/diffview.nvim",
    dev = true,
    cmd = { "DiffviewOpen", "DiffviewFileHistory", "DiffviewClose" },
    keys = function()
      local function toggle(cmd)
        return function()
          vim.cmd(require("diffview.lib").get_current_view() and "DiffviewClose" or cmd)
        end
      end
      return {
        { "<leader>gd", toggle("DiffviewOpen"), desc = "Diff view (uncommitted)" },
        { "<leader>gf", toggle("DiffviewFileHistory %"), desc = "File history" },
        { "<leader>gF", toggle("DiffviewFileHistory"), desc = "Repo history" },
        { "<leader>gf", ":DiffviewFileHistory<cr>", mode = "x", desc = "Selection history" },
      }
    end,
    opts = function()
      local close = { "n", "q", "<cmd>DiffviewClose<cr>", { desc = "Close diff view" } }
      return {
        enhanced_diff_hl = true,
        use_icons = vim.g.nerd_font,
        signs = not vim.g.nerd_font and { fold_closed = ">", fold_open = "v" } or nil,
        keymaps = { view = { close }, file_panel = { close }, file_history_panel = { close } },
      }
    end,
  },

  -- :DiffTool {left} {right}: directory diff, changed files in quickfix (built in).
  -- Loaded at startup for `nvim -d dir1 dir2`, which it takes over on VimEnter.
  {
    dir = difftool_dir,
    name = "nvim.difftool",
    cond = has_difftool,
    cmd = "DiffTool",
    lazy = not vim.tbl_contains(vim.v.argv, "-d"),
  },

  -- :Undotree: browse the undo tree in a side window (built in)
  {
    dir = undotree_dir,
    name = "nvim.undotree",
    cond = has_undotree,
    cmd = "Undotree",
    keys = {
      { "<leader>uu", "<cmd>Undotree<cr>", desc = "Undo tree" },
    },
  },

  -- Lists in a side panel: diagnostics, symbols, references, quickfix, todos
  {
    "folke/trouble.nvim",
    dev = true,
    cmd = "Trouble",
    keys = {
      { "<leader>xx", "<cmd>Trouble diagnostics toggle<cr>", desc = "Diagnostics (Trouble)" },
      { "<leader>xX", "<cmd>Trouble diagnostics toggle filter.buf=0<cr>", desc = "Buffer diagnostics (Trouble)" },
      { "<leader>xQ", "<cmd>Trouble qflist toggle<cr>", desc = "Quickfix list (Trouble)" },
      { "<leader>xL", "<cmd>Trouble loclist toggle<cr>", desc = "Location list (Trouble)" },
      { "<leader>xt", "<cmd>Trouble todo toggle<cr>", desc = "Todo comments (Trouble)" },
      { "<leader>cs", "<cmd>Trouble symbols toggle<cr>", desc = "Symbols (Trouble)" },
      { "<leader>cS", "<cmd>Trouble lsp toggle<cr>", desc = "LSP definitions/references (Trouble)" },
    },
    opts = function()
      local opts = { modes = { lsp = { win = { position = "right" } } } }
      if not vim.g.nerd_font then
        local kinds = {}
        for _, kind in ipairs(vim.lsp.protocol.SymbolKind) do
          kinds[kind] = ""
        end
        opts.icons = {
          indent = { fold_open = "v ", fold_closed = "> " },
          folder_closed = "",
          folder_open = "",
          kinds = kinds,
        }
      end
      return opts
    end,
  },

  -- vim-projectionist: switch between alternate files (.c/.h)
  -- Config in plugin/projectionist.vim
  { "tpope/vim-projectionist", dev = true },

  -- Filetype plugins
  {
    "google/vim-jsonnet",
    dev = true,
    ft = { "jsonnet", "libsonnet" },
    init = function()
      vim.g.jsonnet_fmt_on_save = 0
    end,
  },
  { "nathangrigg/vim-beancount", dev = true, ft = "beancount" },

  -- Align CSV/TSV columns as a table (virtual text, file is unchanged)
  -- Enable with automatic delimiter detection:
  --   :CsvViewToggle
  -- Enable with specific settings:
  --   :CsvViewToggle delimiter=, display_mode=border header_lnum=1
  {
    "hat0uma/csvview.nvim",
    dev = true,
    cond = vim.fn.has("nvim-0.10") == 1,
    --cmd = { "CsvViewEnable", "CsvViewDisable", "CsvViewToggle" },
    cmd = { "CsvViewToggle" },
    keys = {
      { "<leader>uc", "<cmd>CsvViewToggle<cr>", desc = "Toggle CSV View" },
    },
    opts = {
      parser = { comments = { "#" } },
      view = { display_mode = "border" },
      keymaps = {
        textobject_field_inner = { "if", mode = { "o", "x" } },
        textobject_field_outer = { "af", mode = { "o", "x" } },
      },
    },
  },

  -- Render markdown in-buffer (headings, lists, code blocks, tables, etc.)
  -- Uses the markdown/markdown_inline treesitter parsers bundled with nvim 0.10+.
  -- Rendering is enabled by default and hidden on the cursor line.
  --   :RenderMarkdown toggle
  {
    "MeanderingProgrammer/render-markdown.nvim",
    dev = true,
    ft = markdown_fts,
    dependencies = { vim.g.icons_plugin },
    keys = {
      { "<leader>um", "<cmd>RenderMarkdown toggle<cr>", desc = "Toggle Markdown Render" },
    },
    opts = {
      file_types = markdown_fts,
      -- No heading icons, no sign column icons
      heading = {
        sign = false,
        icons = {},
      },
      -- Checkboxes left as plain text
      checkbox = { enabled = false },
      -- Block-width code blocks with language tab
      code = {
        sign = false,
        width = "block",
        right_pad = 1,
        min_width = 80,
        disable_background = false,
        language_border = " ",
        language_left = vim.g.nerd_font and "" or "",
        language_right = vim.g.nerd_font and "" or "",
      },
      pipe_table = { style = "normal" },
    },
  },

  -- Dependencies
  { "nvim-lua/plenary.nvim", dev = true, lazy = true },
}
