local M = {}

function M.setup(opts)
  assert(vim.fn.has("nvim-0.13.0") == 1, "file-tools.nvim requires Neovim 0.13.0+")
  require("file_tools.config").setup(opts)
  require("file_tools.commands").setup()
  require("file_tools.save_hint").setup()
  require("file_tools.integrations.workspace").setup()
end

function M.dispose()
  for _, name in ipairs({ "integrations.workspace", "tree", "privileged", "theme", "save_hint", "commands" }) do
    local module = package.loaded["file_tools." .. name]
    if module and module.dispose then
      module.dispose()
    end
  end

  require("file_tools.config").setup()
end

for _, name in ipairs({ "open_external", "open_at_cursor" }) do
  M[name] = function(...)
    return require("file_tools.opener")[name](...)
  end
end

function M.capabilities()
  return require("file_tools.lsp").capabilities()
end

for _, name in ipairs({ "open", "close", "toggle", "find" }) do
  M[name] = function(...)
    return require("file_tools.tree")[name](...)
  end
end

for _, name in ipairs({ "create", "rename", "copy", "delete", "reconcile" }) do
  M[name] = function(...)
    return require("file_tools.operations")[name](...)
  end
end

for _, name in ipairs({ "read", "write" }) do
  M["privileged_" .. name] = function(...)
    return require("file_tools.privileged")[name](...)
  end
end

return M
