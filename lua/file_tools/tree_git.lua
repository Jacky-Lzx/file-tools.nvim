local M = {}

local groups = { "FileToolsGitUntracked", "FileToolsGitStaged", "FileToolsGitModified", "FileToolsGitConflict" }

local function project(root, snapshot)
  local real_root = vim.uv.fs_realpath(root) or root
  local prefix = real_root == "/" and real_root or real_root .. "/"
  local marks = {}

  local function visible(name)
    if name == real_root then
      return root
    end
    if name:sub(1, #prefix) == prefix then
      return vim.fs.joinpath(root, name:sub(#prefix + 1))
    end
  end

  local function mark(name, level, badge)
    local entry = marks[name] or {}
    if not entry.level or entry.level < level then
      entry.level = level
      entry.group = groups[level]
    end
    entry.badge = badge or entry.badge
    marks[name] = entry
  end

  local function mark_parents(name, level)
    while name ~= root do
      name = vim.fs.dirname(name)
      if marks[name] and marks[name].level >= level then
        return
      end
      mark(name, level)
    end
  end

  for name, status in pairs(snapshot.by_path) do
    local staged, unstaged = status.staged, status.unstaged
    local level = status.conflict and 4 or unstaged and 3 or staged and 2 or 1
    local path = visible(name)
    if path then
      local missing = status.untracked and "?" or "."
      local badge = status.conflict or (staged or missing) .. (unstaged or missing)
      mark(path, level, badge)
      mark_parents(path, level)
    end
    local source = status.old_path and visible(status.old_path)
    if source then
      mark_parents(source, level)
    end
  end
  return next(marks) and marks or nil
end

function M.read(root, callback)
  local ok, provider = pcall(require, "git_tools.worktree_status")
  if not ok or type(provider) ~= "table" or type(provider.read) ~= "function" then
    callback()
    return
  end
  provider.read(root, function(_, snapshot)
    callback(snapshot and snapshot.root, snapshot and project(root, snapshot))
  end)
end

return M
