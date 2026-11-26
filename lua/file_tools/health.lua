local M = {}

function M.check()
  vim.health.start("file-tools.nvim")
  if vim.fn.has("nvim-0.12") == 0 then
    vim.health.error("Neovim 0.12+ is required", { "Upgrade Neovim" })
  elseif not pcall(require, "base_tools.config") or not pcall(require, "base_tools.context") then
    vim.health.error(
      "base-tools.nvim configuration and error context are required",
      { "Install or update base-tools.nvim" }
    )
  else
    vim.health.ok("File browser runtime requirements are satisfied.")
  end
end

return M
