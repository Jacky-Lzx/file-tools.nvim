local h = dofile("tests/helpers.lua")
local file_tools = require("file_tools")
local tree = require("file_tools.tree")
local integration = require("file_tools.integrations.workspace")

local registered, removed = nil, false
local fake = {
  register_session_provider = function(provider)
    registered = provider
    return {
      remove = function()
        removed = true
      end,
    }
  end,
}

package.loaded.workspace_tools = fake
integration.dispose()
file_tools.setup({ tree = { show_hidden = false } })
assert(registered and registered.name == "file-tools", "workspace provider was not registered")
assert(type(registered.before_capture) == "function" and type(registered.after_capture) == "function")

h.write(h.root .. "/a.txt")
h.write(h.root .. "/src/child.lua")
vim.cmd.edit(h.root .. "/a.txt")
local state = tree.open({ root = h.root, focus = false })
state.expanded[h.root .. "/src"] = true
tree.refresh(state, h.root .. "/src/child.lua")
local sidecar = vim.fn.tempname() .. ".file-tools.json"
local function context(reason)
  return {
    reason = reason,
    sidecar = function(name)
      assert(name == "file-tools")
      return sidecar
    end,
  }
end

local snapshot = registered.before_capture(context("manual_save"))
assert(vim.fn.filereadable(sidecar) == 1, "tree sidecar was not written")
assert(tree.state() == nil, "tree was not closed before capture")
registered.after_capture(context("manual_save"), snapshot)
assert(tree.state() and tree.state().root == h.root, "tree was not restored after manual save")
assert(tree.state().expanded[h.root .. "/src"], "tree expansion was not restored")

registered.before_restore(context("manual_restore"))
assert(tree.state() == nil, "tree was not closed before restore")
registered.after_restore(context("manual_restore"))
assert(tree.state() and tree.state().root == h.root, "tree was not restored from the sidecar")
assert(tree.state().expanded[h.root .. "/src"], "tree sidecar lost expansion state")
tree.close_all()

vim.api.nvim_exec_autocmds("User", {
  pattern = "WorkspaceToolsDeleted",
  data = {
    sidecar = function()
      return sidecar
    end,
  },
})
assert(vim.fn.filereadable(sidecar) == 0, "deleted workspace did not remove the tree sidecar")

file_tools.dispose()
assert(removed, "workspace provider handle was not removed")
assert(vim.fn.exists("#FileToolsWorkspace") == 0, "workspace integration augroup leaked")

-- Load-order handshake: workspace-tools may load after file-tools.
package.loaded.workspace_tools = nil
registered, removed = nil, false
integration.setup()
assert(vim.fn.exists("#FileToolsWorkspace") == 1, "workspace ready listener was not installed")
package.loaded.workspace_tools = fake
vim.api.nvim_exec_autocmds("User", { pattern = "WorkspaceToolsReady" })
assert(registered and registered.name == "file-tools", "WorkspaceToolsReady did not register the provider")
integration.dispose()
assert(removed, "workspace ready provider was not removed")

package.loaded.workspace_tools = nil
h.count = h.count + 1
print("ok workspace tree provider")
h.finish()
