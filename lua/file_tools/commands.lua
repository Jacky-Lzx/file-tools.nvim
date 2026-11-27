local user_command = require("base_tools.user_command")
local context = require("file_tools.context")
local levels = vim.log.levels

local M = {}
local registry = user_command.new({
  context = context,
  on_error = function(err)
    context:notify(err, levels.ERROR)
  end,
})

local function action_path(args)
  local path = args.args:match("^%S+%s*(.-)$")
  return path ~= "" and path or nil
end

local function sudo_read(args)
  require("file_tools").privileged_read(action_path(args), { force = args.fargs[1] == "sudo_read!" })
end

function M.setup()
  local actions = {
    {
      name = "toggle",
      run = function(args)
        require("file_tools").toggle({ root = action_path(args) })
      end,
    },
    {
      name = "open",
      run = function(args)
        require("file_tools").open({ root = action_path(args) })
      end,
    },
    {
      name = "close",
      run = function()
        require("file_tools").close()
      end,
    },
    {
      name = "find",
      run = function(args)
        require("file_tools").find({ root = action_path(args) })
      end,
    },
    {
      name = "refresh",
      run = function()
        require("file_tools.tree").refresh()
      end,
    },
    {
      name = "create",
      run = function(args)
        local path = action_path(args)
        if not path then
          context:notify("expected a path", levels.ERROR)
          return
        end

        local event, failure = require("file_tools").create(path, { directory = path:sub(-1) == "/" })
        if not event then
          context:notify(failure, levels.ERROR)
        end
      end,
    },
    {
      name = "rename",
      run = function(args)
        local path = action_path(args)
        if not path then
          context:notify("expected a destination path", levels.ERROR)
          return
        end
        local event, failure = require("file_tools").rename(vim.api.nvim_buf_get_name(0), path)
        if not event then
          context:notify(failure, levels.ERROR)
        end
      end,
    },
    {
      name = "sudo_read",
      run = sudo_read,
    },
    {
      name = "sudo_read!",
      run = sudo_read,
    },
    {
      name = "sudo_write",
      run = function(args)
        require("file_tools").privileged_write(action_path(args))
      end,
    },
  }

  local group = user_command.group("FileTools", {
    default = "toggle",
    actions = actions,
    on_unknown = function(args)
      context:notify("unknown action: " .. args.fargs[1], levels.ERROR)
    end,
  }, {
    desc = "File tree and operations, including sudo read and write",
    context = context,
  })

  group[3].complete = function(lead, line)
    if not line:match("^%s*FileTools%s+[^%s]*$") then
      -- The argument is a single literal path, so completion must preserve its spaces.
      return vim.fn.getcompletion(lead, "file")
    end

    local matches = {}
    for _, action in ipairs(actions) do
      if action.name ~= "sudo_read!" and vim.startswith(action.name, lead) then
        matches[#matches + 1] = action.name
      end
    end
    return matches
  end

  registry.create(group[1], group[2], group[3])
end

function M.dispose()
  registry.delete("FileTools")
end

return M
