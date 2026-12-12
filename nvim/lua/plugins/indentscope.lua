-- Indent guide for the cursor's scope (mini.indentscope), off by default
-- (<leader>ug). Also ii/ai (scope text objects), [i/]i (jump to its
-- top/bottom).

local function toggle()
  vim.g.miniindentscope_disable = not vim.g.miniindentscope_disable
  local indentscope = require("mini.indentscope")
  if vim.g.miniindentscope_disable or vim.b.miniindentscope_disable then
    indentscope.undraw()
  else
    indentscope.draw()
  end
  vim.notify("Indent guide " .. (vim.g.miniindentscope_disable and "off" or "on"))
end

return {
  -- A spec of its own for mini.nvim's module: a 2nd mini.nvim spec's config
  -- would replace init.lua's
  {
    "indentscope",
    virtual = true,
    dependencies = { "nvim-mini/mini.nvim" },
    event = "VeryLazy",
    keys = {
      { "<leader>ug", toggle, desc = "Toggle Indent Guide" },
    },
    init = function()
      vim.g.miniindentscope_disable = true
    end,
    config = function()
      local indentscope = require("mini.indentscope")
      indentscope.setup({
        draw = { delay = 0, animation = indentscope.gen_animation.none() },
        options = { try_as_border = true }, -- on a function header: its body
        symbol = "│",
      })
      -- Not in plugin buffers: terminals, nvim-tree, help, lazy, Trouble...
      vim.api.nvim_create_autocmd({ "FileType", "TermOpen" }, {
        group = vim.api.nvim_create_augroup("indentscope_disable", {}),
        callback = function(ev)
          if vim.bo[ev.buf].buftype ~= "" then
            vim.b[ev.buf].miniindentscope_disable = true
          end
        end,
      })
    end,
  },
}
