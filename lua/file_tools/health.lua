local M = {}

local required_base_tools = "^0.1.17"

function M.check()
  vim.health.start("file-tools.nvim")

  if vim.fn.has("nvim-0.13.0") == 0 then
    vim.health.error("Neovim 0.13.0+ is required", { "Upgrade Neovim" })
    return
  end

  local ok, base_tools = pcall(require, "base_tools")
  if not ok then
    vim.health.error("Could not load base-tools.nvim:\n" .. tostring(base_tools), {
      "Install base-tools.nvim " .. required_base_tools,
    })
    return
  end

  local version = type(base_tools) == "table" and base_tools.version
  if type(version) ~= "string" or not vim.version.range(required_base_tools):has(version) then
    local found = type(version) == "string" and version or "no version reported"
    vim.health.error(("base-tools.nvim %s is required (found %s)"):format(required_base_tools, found), {
      "Install a compatible base-tools.nvim version",
    })
    return
  end

  vim.health.ok("base-tools.nvim " .. version .. " is compatible.")
end

return M
