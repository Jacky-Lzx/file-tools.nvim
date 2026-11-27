local path = require("base_tools.path")
local M = { remap = path.remap, relative = path.relative }

function M.absolute(value, cwd)
  return path.absolute(value, { cwd = cwd, symlinks = "parent" })
end

-- Keep the directory and suffix editable while selecting the rename target.
function M.rename_default(name, directory)
  local base = vim.fs.basename(name)
  local stem, suffix = base, ""
  if not directory then
    stem, suffix = base:match("^(.+)(%.tar%.[^.]+)$")
    if not stem then
      stem, suffix = base:match("^(.+)(%.[^.]+)$")
    end
    stem, suffix = stem or base, suffix or ""
  end

  return { name:sub(1, #name - #base), { text = stem, selected = true }, suffix }
end

function M.contains(root, target)
  -- Buffer names can be empty or virtual names such as term://.
  return target ~= "" and not target:match("^%a[%w+.-]*://") and path.contains(root, target)
end

return M
