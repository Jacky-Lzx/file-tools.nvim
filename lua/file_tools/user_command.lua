local context = require("file_tools.context")

return require("base_tools.user_command").new({
  context = context,
  on_error = function(err)
    context:notify(err, vim.log.levels.ERROR)
  end,
})
