local api, uv = vim.api, vim.uv
local context = require("file_tools.context")
local M = {}
local group
local save_commands = { write = true, update = true, wq = true, xit = true, exit = true }
local write_errors = { E45 = true, E212 = true, E504 = true, E505 = true }

local function permission_denied(path)
  local stat, _, code = uv.fs_stat(path)
  if stat then
    return stat.type == "file" and uv.fs_access(path, "W") == false
  end

  if code == "ENOENT" then
    local parent = vim.fs.dirname(path)
    local directory = uv.fs_stat(parent)
    return directory and directory.type == "directory" and uv.fs_access(parent, "WX") == false
  end

  return code == "EACCES" or code == "EPERM"
end

function M.setup()
  local owner = api.nvim_create_augroup("FileToolsSaveHint", { clear = true })
  group = owner

  api.nvim_create_autocmd("CmdlineLeave", {
    group = owner,
    pattern = ":",
    callback = function()
      if vim.v.event.abort or vim.bo.buftype ~= "" or not vim.bo.modified then
        return
      end

      local ok, command = pcall(api.nvim_parse_cmd, vim.fn.getcmdline(), {})
      if not ok or not save_commands[command.cmd] then
        return
      end
      if command.range or #command.args > 0 or command.nextcmd ~= "" or command.mods.emsg_silent then
        return
      end

      local buf = api.nvim_get_current_buf()
      local path = api.nvim_buf_get_name(buf)
      if path == "" or path:match("^%a[%w+.-]*://") then
        return
      end

      -- The native command runs after CmdlineLeave, including its early readonly check.
      vim.schedule(function()
        if group ~= owner or api.nvim_get_current_buf() ~= buf or api.nvim_buf_get_name(buf) ~= path then
          return
        end

        local code = vim.v.errmsg:match("^(E%d+):")
        if not (vim.bo[buf].modified and write_errors[code] and permission_denied(path)) then
          return
        end

        if vim.fn.executable("sudo") == 1 then
          context:notify("Use :FileTools sudo_write to save this file with sudo.", vim.log.levels.WARN)
        end
      end)
    end,
  })
end

function M.dispose()
  if group then
    api.nvim_del_augroup_by_id(group)
    group = nil
  end
end

return M
