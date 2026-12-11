-- Optional workspace-tools adapter. Requiring this module loads no workspace module.
local M = {}

local group = "FileToolsWorkspace"
local handle

local function available()
  local workspace = package.loaded.workspace_tools
  if type(workspace) == "table" and type(workspace.register_session_provider) == "function" then
    return workspace
  end
end

local function notify(message)
  vim.notify("file-tools: " .. tostring(message), vim.log.levels.WARN)
end

local function read_snapshot(path)
  local ok, data = pcall(function()
    return vim.json.decode(table.concat(vim.fn.readfile(path), "\n"))
  end)
  if not ok or type(data) ~= "table" or not vim.islist(data) then
    return nil
  end
  return data
end

local function provider()
  return {
    name = "file-tools",
    priority = 100,
    before_capture = function(ctx)
      local tree = require("file_tools.tree")
      local snapshot = tree.snapshot()
      local path = ctx.sidecar and ctx.sidecar("file-tools")
      if path then
        local ok, err = pcall(require("base_tools.file").write_atomic, path, vim.json.encode(snapshot))
        if not ok then
          notify(err)
        end
      end
      tree.close_all()
      return snapshot
    end,
    after_capture = function(ctx, snapshot)
      if ctx.reason ~= "exit_save" and snapshot then
        pcall(require("file_tools.tree").restore, snapshot)
      end
    end,
    before_restore = function()
      require("file_tools.tree").close_all()
    end,
    after_restore = function(ctx)
      local path = ctx.sidecar and ctx.sidecar("file-tools")
      if not path or vim.fn.filereadable(path) == 0 then
        return
      end
      local snapshot = read_snapshot(path)
      if snapshot then
        pcall(require("file_tools.tree").restore, snapshot)
      end
    end,
  }
end

local function deleted(ev)
  local data = ev.data or {}
  if data.sidecar then
    local path = data.sidecar("file-tools")
    if path and vim.fn.filereadable(path) == 1 then
      vim.fn.delete(path)
    end
  end
end

function M.setup()
  pcall(vim.api.nvim_del_augroup_by_name, group)
  local augroup = vim.api.nvim_create_augroup(group, { clear = true })
  vim.api.nvim_create_autocmd("User", {
    group = augroup,
    pattern = "WorkspaceToolsDeleted",
    callback = deleted,
  })

  local workspace = available()
  if workspace then
    if not handle then
      local ok, result = pcall(workspace.register_session_provider, provider())
      if ok then
        handle = result
      end
    end
    return
  end

  vim.api.nvim_create_autocmd("User", {
    group = augroup,
    pattern = "WorkspaceToolsReady",
    once = true,
    callback = function()
      if handle then
        return
      end
      local loaded = available()
      if loaded then
        local ok, result = pcall(loaded.register_session_provider, provider())
        if ok then
          handle = result
        end
      end
    end,
  })
end

function M.dispose()
  if handle then
    pcall(handle.remove, handle)
    handle = nil
  end
  pcall(vim.api.nvim_del_augroup_by_name, group)
end

return M
