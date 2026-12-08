local M = {}

local UNTRACKED, STAGED, MODIFIED, CONFLICT = 1, 2, 3, 4
local styles = {
  [UNTRACKED] = { group = "FileToolsGitUntracked", category = "git", name = "untracked", fallback = "" },
  [STAGED] = { group = "FileToolsGitStaged", category = "ui", name = "check", fallback = "󰄬" },
  [MODIFIED] = { group = "FileToolsGitModified", category = "git", name = "modified", fallback = "" },
  [CONFLICT] = { group = "FileToolsGitConflict", category = "git", name = "conflict", fallback = "" },
}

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

  local function mark(name, level, badge, icons)
    local entry = marks[name] or {}
    if not entry.level or entry.level < level then
      entry.level = level
      entry.group = styles[level].group
    end
    entry.badge = badge or entry.badge
    entry.icons = icons or entry.icons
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
    local level = status.conflict and CONFLICT or unstaged and MODIFIED or staged and STAGED or UNTRACKED
    local path = visible(name)
    if path then
      local missing = status.untracked and "?" or "."
      local badge = status.conflict or (staged or missing) .. (unstaged or missing)
      local icons
      if level == MODIFIED and staged then
        icons = { STAGED, MODIFIED }
      elseif level == STAGED and status.untracked then
        icons = { STAGED, UNTRACKED }
      end
      mark(path, level, badge, icons)
      mark_parents(path, level)
    end
    local source = status.old_path and visible(status.old_path)
    if source then
      mark_parents(source, level)
    end
  end
  return next(marks) and marks or nil
end

function M.icon_badges()
  local shared = package.loaded["theme_tools.icons"]
  local get = type(shared) == "table" and type(shared.get) == "function" and shared.get
  local icons = {}
  for level, style in ipairs(styles) do
    local glyph = get and get(style.category, style.name) or style.fallback
    icons[level] = { glyph = glyph, group = style.group, width = vim.fn.strdisplaywidth(glyph) }
  end

  return function(mark)
    local chunks, width = {}, 0
    for _, level in ipairs(mark.icons or { mark.level }) do
      local icon = icons[level]
      if icon.width > 0 then
        if width > 0 then
          chunks[#chunks + 1] = { " " }
          width = width + 1
        end
        chunks[#chunks + 1] = { icon.glyph, icon.group }
        width = width + icon.width
      end
    end
    if width > 0 then
      return chunks, width
    end
  end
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
