vim.opt.rtp:prepend(vim.fn.getcwd())
local registry = require("base_tools.user_command").new({ context = require("file_tools.context") })
local function exercise(buffer)
  local function command()
    return (buffer and vim.api.nvim_buf_get_commands(buffer, {}) or vim.api.nvim_get_commands({})).OwnedCommandFixture
  end
  local calls = 0
  local stale = registry.create("OwnedCommandFixture", function(args)
    assert(args.bang and args.args == "two words")
    calls = calls + 1
  end, { nargs = "?", bang = true, desc = "same description" }, buffer)
  vim.cmd("OwnedCommandFixture! two words")
  assert(calls == 1)
  local cleanup = registry.create("OwnedCommandFixture", function()
    calls = calls + 10
  end, { desc = "same description" }, buffer)
  stale()
  vim.cmd("OwnedCommandFixture")
  assert(calls == 11)
  local create = buffer and function(...)
    vim.api.nvim_buf_create_user_command(buffer, ...)
  end or vim.api.nvim_create_user_command
  create("OwnedCommandFixture", function() end, { desc = "same description" })
  local user = command()
  local ok, err = pcall(registry.create, "OwnedCommandFixture", function() end, { force = true }, buffer)
  assert(
    not ok and err == "file-tools.nvim [user_command.create]: Command already exists: OwnedCommandFixture",
    tostring(err)
  )
  cleanup()
  registry.delete("OwnedCommandFixture", buffer)
  assert(vim.deep_equal(user, command()))
  if buffer then
    vim.api.nvim_buf_del_user_command(buffer, "OwnedCommandFixture")
  else
    vim.api.nvim_del_user_command("OwnedCommandFixture")
  end
end
exercise(nil)
exercise(vim.api.nvim_get_current_buf())

local plugin = require("file_tools")
vim.api.nvim_create_user_command("FileTools", function() end, {})
local existing = vim.api.nvim_get_commands({}).FileTools
local ok, err = pcall(plugin.setup)
assert(not ok and err == "file-tools.nvim [user_command.create]: Command already exists: FileTools", tostring(err))
assert(vim.deep_equal(existing, vim.api.nvim_get_commands({}).FileTools))
assert(vim.fn.exists(":FileToolsRead") == 0 and vim.fn.exists(":FileToolsWrite") == 0)
vim.api.nvim_del_user_command("FileTools")

plugin.setup()
assert(vim.fn.exists(":FileTools") == 2)
assert(vim.fn.exists(":FileToolsRead") == 0 and vim.fn.exists(":FileToolsWrite") == 0)

local notifications = {}
local notify, create, read = vim.notify, plugin.create, plugin.privileged_read
vim.notify = function(message, level, opts)
  assert(opts.title == "file-tools.nvim" and opts.source == "file-tools.nvim", vim.inspect(opts))
  notifications[#notifications + 1] = { message, opts.body, level }
end
plugin.create = function()
  return nil, "unable to create fixture"
end
plugin.privileged_read = function(path, opts)
  assert(path == nil and opts.force == false)
  plugin.setup(false)
end

local invoked, failure = pcall(function()
  vim.cmd("FileTools create")
  vim.cmd("FileTools create fixture")
  vim.cmd("FileTools sudo_read")
  assert(plugin.open_at_cursor() == nil)
end)
vim.notify, plugin.create, plugin.privileged_read = notify, create, read
assert(invoked, failure)
assert(
  vim.deep_equal(notifications, {
    { "file-tools.nvim: expected a path", "expected a path", vim.log.levels.ERROR },
    { "file-tools.nvim: unable to create fixture", "unable to create fixture", vim.log.levels.ERROR },
    {
      "file-tools.nvim [config.resolve]: Config options must be a table",
      "[config.resolve]: Config options must be a table",
      vim.log.levels.ERROR,
    },
    { "file-tools.nvim: No path or URL found", "No path or URL found", vim.log.levels.WARN },
  }),
  vim.inspect(notifications)
)

local root = vim.fn.tempname()
assert(vim.fn.mkdir(root) == 1)
local original = root .. "/file with spaces.txt"
local renamed = root .. "/renamed with spaces.txt"
vim.cmd("FileTools create " .. original)
assert(vim.uv.fs_stat(original))
assert(vim.deep_equal(vim.fn.getcompletion("FileTools re", "cmdline"), { "refresh", "rename" }))
assert(vim.deep_equal(vim.fn.getcompletion("FileTools open " .. root .. "/file", "cmdline"), { original }))
assert(vim.deep_equal(vim.fn.getcompletion("FileTools su", "cmdline"), { "sudo_read", "sudo_write" }))
assert(vim.deep_equal(vim.fn.getcompletion("FileTools sudo_r", "cmdline"), { "sudo_read" }))
for _, command in ipairs({ "FileTools sudo_read", "FileTools sudo_read!", "FileTools sudo_write" }) do
  assert(vim.deep_equal(vim.fn.getcompletion(command .. " " .. root .. "/file", "cmdline"), { original }))
end

local write = plugin.privileged_write
local read_call
local writes = {}
plugin.privileged_read = function(path, opts)
  read_call = { path = path, force = opts.force }
end
plugin.privileged_write = function(path)
  writes[#writes + 1] = { path = path }
end
assert(not pcall(vim.cmd, "FileTools! sudo_read"))
vim.cmd("FileTools sudo_read! " .. original)
vim.cmd("FileTools sudo_write " .. renamed)
vim.cmd("FileTools sudo_write")
plugin.privileged_read, plugin.privileged_write = read, write
assert(vim.deep_equal(read_call, { path = original, force = true }))
assert(vim.deep_equal(writes, { { path = renamed }, {} }))

vim.cmd("edit " .. vim.fn.fnameescape(original))
vim.cmd("FileTools rename " .. renamed)
assert(not vim.uv.fs_stat(original) and vim.uv.fs_stat(renamed))
vim.cmd("FileTools")
assert(require("file_tools.tree").state())
vim.cmd("FileTools close")
assert(not require("file_tools.tree").state())
vim.cmd.bwipeout()
vim.fn.delete(root, "rf")

plugin.dispose()
assert(
  vim.fn.exists(":FileTools") == 0 and vim.fn.exists(":FileToolsRead") == 0 and vim.fn.exists(":FileToolsWrite") == 0
)
print("Commands: ownership, reload, conflict, cleanup, subcommand dispatch and literal paths passed")
