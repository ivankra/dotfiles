-- Ctrl+Shift+arrows: switch window
-- Super+Ctrl+Shift+arrows: resize window
--
-- The plugin coordinates with tmux so that the same keys
-- seamlessly work between nvim windows and tmux panes.

local keys = {}
for _, dir in ipairs({ "Left", "Down", "Up", "Right" }) do
  local name, modes = dir:lower(), { "n", "x", "i", "t" }
  table.insert(keys, {
    "<C-S-" .. dir .. ">",
    function()
      require("smart-splits")["move_cursor_" .. name]()
    end,
    mode = modes,
    desc = "Go to " .. name .. " window/pane",
  })
  table.insert(keys, {
    "<C-S-D-" .. dir .. ">",
    function()
      require("smart-splits")["resize_" .. name]()
    end,
    mode = modes,
    desc = "Resize window/pane " .. name,
  })
end

return {
  {
    "smart-splits-nvim/smart-splits.nvim",
    dev = true,
    cond = vim.fn.has("nvim-0.11") == 1,
    lazy = false, -- the backend sets tmux's @pane-is-vim when loaded
    dependencies = {
      { "smart-splits-nvim/backend-tmux", name = "smart-splits-backend-tmux", dev = true },
    },
    opts = {
      move = { at_edge = "stop" },
      mux = {
        backend = "smart-splits-backend-tmux",
        warn_if_unusable = false, -- outside tmux
      },
    },
    config = function(_, opts)
      -- The backend takes @pane-is-vim 1 to mean nested. Unless we are (in a
      -- vim/nvim :terminal), clear a stale 1 left by a killed vim/nvim.
      local tmux, pane = require("smart-splits-backend-tmux.tmux"), vim.env.TMUX_PANE
      if tmux.is_in_session() and pane and not vim.env.NVIM and not vim.env.VIM_TERMINAL then
        tmux.set_pane_is_vim(pane, false)
      end
      require("smart-splits").setup(opts)
    end,
    keys = keys,
  },
}
