local validators = require("base_tools.config.validators")
local boolean = validators.type("boolean")

local schema = require("base_tools.config").new({
  lsp = {
    default_choice = "enabled",
    choices = {
      enabled = {
        fields = {
          timeout_ms = {
            default = 1500,
            validate = function(value)
              return type(value) == "number" and value > 0 and value < math.huge, "must be a positive finite number"
            end,
          },
        },
        validate = function(value)
          return value.enabled == nil, "field 'enabled' was removed. Set lsp = false to disable LSP integration."
        end,
      },
      disabled = { value = false },
    },
  },
  tree = {
    fields = {
      width = { default = 40, validate = validators.range(10) },
      indent = { default = 2, validate = validators.integer(0) },
      side = { default = "left", validate = validators.one_of({ "left", "right" }) },
      show_hidden = { default = false, validate = boolean },
      follow = { default = true, validate = boolean },
      max_entries = { default = 5000, validate = validators.range(2) },
      icons = { default = true, validate = boolean },
      git = { default = false, validate = boolean },
      git_badges = { default = false, validate = validators.one_of({ false, true, "icons" }) },
      keymap = {
        validate = validators.optional(function(value)
          return require("file_tools.tree").validate_keymap(value)
        end),
      },
    },
  },
  opener = { validate = validators.optional(validators.type("function")) },
}, { context = require("file_tools.context") })

local M = { options = schema:get() }

function M.setup(opts)
  M.options = schema:resolve(opts)
end

return M
