local M = {}

local function notify_error(err)
  vim.notify("file-tools: " .. tostring(err), vim.log.levels.ERROR)
end

local function report_errors(run)
  return function(args)
    local ok, err = pcall(run, args)
    if not ok then
      notify_error(err)
    end
  end
end

local function action_path(args)
  local path = args.args:match("^%S+%s*(.-)$")
  return path ~= "" and path or nil
end

function M.setup()
  local actions = {
    {
      name = "toggle",
      run = report_errors(function(args)
        require("file_tools").toggle({ root = action_path(args) })
      end),
    },
    {
      name = "open",
      run = report_errors(function(args)
        require("file_tools").open({ root = action_path(args) })
      end),
    },
    {
      name = "close",
      run = report_errors(function()
        require("file_tools").close()
      end),
    },
    {
      name = "find",
      run = report_errors(function(args)
        require("file_tools").find({ root = action_path(args) })
      end),
    },
    {
      name = "refresh",
      run = report_errors(function()
        require("file_tools.tree").refresh()
      end),
    },
    {
      name = "create",
      run = report_errors(function(args)
        local path = assert(action_path(args), "expected a path")
        local event, failure = require("file_tools").create(path, { directory = path:sub(-1) == "/" })
        assert(event, failure)
      end),
    },
    {
      name = "rename",
      run = report_errors(function(args)
        local path = assert(action_path(args), "expected a destination path")
        local event, failure = require("file_tools").rename(vim.api.nvim_buf_get_name(0), path)
        assert(event, failure)
      end),
    },
  }

  local group = require("base_tools.user_command").group("FileTools", {
    default = "toggle",
    actions = actions,
    on_unknown = function(args)
      notify_error("unknown FileTools action: " .. args.fargs[1])
    end,
  }, {
    desc = "File tree and operations",
    context = require("file_tools.context"),
  })

  group[3].complete = function(lead, line)
    if not line:match("^%s*FileTools%s+[^%s]*$") then
      -- The argument is a single literal path, so completion must preserve its spaces.
      return vim.fn.getcompletion(lead, "file")
    end

    local matches = {}
    for _, action in ipairs(actions) do
      if vim.startswith(action.name, lead) then
        matches[#matches + 1] = action.name
      end
    end
    return matches
  end

  local privileged = { nargs = "?", bang = true, complete = "file", desc = "Read or write a file using sudo" }
  require("file_tools.user_command").create_many({
    {
      "FileToolsRead",
      report_errors(function(args)
        require("file_tools").privileged_read(args.args ~= "" and args.args or nil, { force = args.bang })
      end),
      privileged,
    },
    {
      "FileToolsWrite",
      report_errors(function(args)
        require("file_tools").privileged_write(args.args ~= "" and args.args or nil, { force = args.bang })
      end),
      privileged,
    },
    group,
  })
end

return M
