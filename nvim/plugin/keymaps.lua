-- Global key bindings

-- Window navigation: Ctrl+hjkl/arrows, Shift+arrows {{{
vim.keymap.set("n", "<C-h>", "<C-w><C-h>", { desc = "Go to left window" })
vim.keymap.set("n", "<C-j>", "<C-w><C-j>", { desc = "Go to lower window" })
vim.keymap.set("n", "<C-k>", "<C-w><C-k>", { desc = "Go to upper window" })
-- nvim 0.13+ built-in multicursor (Q, <C-LeftMouse>, zq): its cursors are
-- extmarks in this namespace, and the default <C-l> clears them
local function clear_multicursor()
  vim.api.nvim_buf_clear_namespace(0, vim.api.nvim_create_namespace("nvim.multicursor"), 0, -1)
end
-- Also what the default <C-l> does: clear search highlight and multicursors, update diffs
vim.keymap.set("n", "<C-l>", function()
  clear_multicursor()
  return "<Cmd>nohlsearch|diffupdate|redraw!<CR><C-w>l"
end, { expr = true, desc = "Go to right window + redraw" })
vim.keymap.set("n", "<S-Left>", "<C-w><C-h>", { desc = "Go to left window" })
vim.keymap.set("n", "<S-Down>", "<C-w><C-j>", { desc = "Go to lower window" })
vim.keymap.set("n", "<S-Up>", "<C-w><C-k>", { desc = "Go to upper window" })
vim.keymap.set("n", "<S-Right>", "<C-w>l", { desc = "Go to right window", silent = true })
--- }}}

-- Switch buffers: Shift+PgUp/PgDown, [b, ]b, <leader>bb {{{
-- Bufferline will override some of these when loaded on VimEnter, after this file
vim.keymap.set({ "n", "i" }, "<S-PageUp>", "<cmd>bprevious<cr>", { desc = "Prev buffer" })
vim.keymap.set({ "n", "i" }, "<S-PageDown>", "<cmd>bnext<cr>", { desc = "Next buffer" })
vim.keymap.set("n", "[b", "<cmd>bprevious<cr>", { desc = "Prev buffer" })
vim.keymap.set("n", "]b", "<cmd>bnext<cr>", { desc = "Next buffer" })
vim.keymap.set("n", "<leader>bb", "<cmd>e #<cr>", { desc = "Switch to other buffer" })
--- }}}

-- Add comment below/above: gco/gcO {{{
-- Opens a line, comments a placeholder x with the built-in gcc (0.10+), then
-- deletes the x, staying in insert mode after the comment marker. "_: without
-- copying the empty line to the clipboard
if vim.fn.has("nvim-0.10") == 1 then
  vim.keymap.set("n", "gco", 'o<esc>V"_cx<esc><cmd>normal gcc<cr>fxa<bs>', { desc = "Add comment below" })
  vim.keymap.set("n", "gcO", 'O<esc>V"_cx<esc><cmd>normal gcc<cr>fxa<bs>', { desc = "Add comment above" })
end
--- }}}

-- Toggle quickfix/location list: <leader>xq/<leader>xl {{{
-- Errors (e.g. E776: No location list) as a notification. Commands as
-- strings: vim.cmd.cclose etc. are 0.8+
local function toggle_list(is_open, close, open)
  local ok, err = pcall(vim.cmd, is_open() and close or open)
  if not ok then
    vim.notify(err, vim.log.levels.ERROR)
  end
end
vim.keymap.set("n", "<leader>xq", function()
  toggle_list(function()
    return vim.fn.getqflist({ winid = 0 }).winid ~= 0
  end, "cclose", "copen")
end, { desc = "Quickfix list" })
vim.keymap.set("n", "<leader>xl", function()
  toggle_list(function()
    return vim.fn.getloclist(0, { winid = 0 }).winid ~= 0
  end, "lclose", "lopen")
end, { desc = "Location list" })
--- }}}

-- Navigate diagnostics: ]e/[e errors, ]w/[w warnings {{{
if vim.diagnostic.jump then
  local function diagnostic_goto(next, severity)
    return function()
      vim.diagnostic.jump({
        count = (next and 1 or -1) * vim.v.count1,
        severity = vim.diagnostic.severity[severity],
      })
    end
  end
  vim.keymap.set("n", "]e", diagnostic_goto(true, "ERROR"), { desc = "Next error" })
  vim.keymap.set("n", "[e", diagnostic_goto(false, "ERROR"), { desc = "Prev error" })
  vim.keymap.set("n", "]w", diagnostic_goto(true, "WARN"), { desc = "Next warning" })
  vim.keymap.set("n", "[w", diagnostic_goto(false, "WARN"), { desc = "Prev warning" })
end
--- }}}

-- Treesitter: <leader>uT toggle highlighting, <leader>ui/uI inspect {{{
if vim.show_pos then
  vim.keymap.set("n", "<leader>uT", function()
    if vim.treesitter.highlighter.active[vim.api.nvim_get_current_buf()] then
      vim.treesitter.stop()
    else
      pcall(vim.treesitter.start) -- no-op without a parser
    end
  end, { desc = "Toggle Treesitter Highlight" })
  vim.keymap.set("n", "<leader>ui", vim.show_pos, { desc = "Inspect Pos" })
  -- I: show each node's language (injections)
  vim.keymap.set("n", "<leader>uI", function()
    vim.treesitter.inspect_tree()
    vim.api.nvim_input("I")
  end, { desc = "Inspect Tree" })
end
--- }}}

-- n forward, N backward, also after ? and #. zv: mappings skip 'foldopen'
vim.keymap.set("n", "n", "'Nn'[v:searchforward].'zv'", { expr = true, desc = "Next search result" })
vim.keymap.set({ "x", "o" }, "n", "'Nn'[v:searchforward]", { expr = true, desc = "Next search result" })
vim.keymap.set("n", "N", "'nN'[v:searchforward].'zv'", { expr = true, desc = "Prev search result" })
vim.keymap.set({ "x", "o" }, "N", "'nN'[v:searchforward]", { expr = true, desc = "Prev search result" })

-- Clear search highlight and multicursors: Esc
vim.keymap.set("n", "<Esc>", function()
  clear_multicursor()
  return "<Cmd>nohlsearch<CR>"
end, { expr = true, desc = "Clear search highlight + multicursors" })

-- Consecutive <Del> presses: one undo step, without copying ("_).
-- Not with a count: <Cmd>undojoin would drop it
vim.keymap.set("n", "<Del>", function()
  local join = vim.v.count == 0 and vim.b.del_tick == vim.b.changedtick and "<Cmd>undojoin<CR>" or ""
  return join .. '"_x' .. "<Cmd>let b:del_tick = b:changedtick<CR>"
end, { expr = true })

-- Current file's directory: <leader>cd
vim.keymap.set("n", "<leader>cd", "<Cmd>cd %:p:h<CR>", { desc = "Change to current file's directory" })

-- Typing %%/ in command mode expands to current file's directory
-- fnameescape(): a dir like notes#1 would otherwise expand # to the alternate file
vim.cmd([[cabbr <expr> %% getcmdtype() == ':' ? fnameescape(expand('%:p:h')) : '%%']])
