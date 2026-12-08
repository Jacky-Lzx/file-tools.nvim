local api = vim.api
local clip = require("base_tools.text").clip
local M = {}
local ns = api.nvim_create_namespace("file_tools.tree")

local status_styles = {
  untracked = { "FileToolsGitUntracked", "git", "untracked", "" },
  staged = { "FileToolsGitStaged", "ui", "check", "󰄬" },
  modified = { "FileToolsGitModified", "git", "modified", "" },
  conflict = { "FileToolsGitConflict", "git", "conflict", "" },
  added = { "FileToolsGitAdded", "git", "added", "" },
  deleted = { "FileToolsGitDeleted", "git", "removed", "" },
  renamed = { "FileToolsGitModified", "ui", "rename", "󰑕" },
}

function M.width(win)
  if not vim.wo[win].wrap then
    local info = vim.fn.getwininfo(win)[1]
    return math.max(0, info.width - info.textoff)
  end
end

local function file_icon(node, group, shared, devicons)
  local icon, icon_group
  if shared then
    icon, icon_group = shared.get(node.directory and "directory" or "file", node.path)
    if node.directory and node.expanded and icon ~= "" then
      icon = shared.current() == "ascii" and "D" or ""
    end
  elseif node.directory then
    icon = node.expanded and "" or ""
  elseif devicons then
    icon, icon_group = devicons.get_icon(node.name, nil, { default = true, strict = true })
  end
  if icon ~= "" then
    return icon or "", icon_group or group
  end
end

local function badges(mark, mode, shared, icons)
  if mode == true and mark.badge then
    local text = " " .. mark.badge
    return { { text, status_styles[mark.kind][1] } }, vim.fn.strdisplaywidth(text)
  end
  if mode == "icons" then
    local chunks, cells = {}, 0
    for _, kind in ipairs(mark.icons or { mark.kind }) do
      local style = status_styles[kind]
      local icon = icons[kind]
      if not icon then
        local glyph = shared and shared.get(style[2], style[3]) or style[4]
        icon = { glyph = glyph, width = vim.fn.strdisplaywidth(glyph) }
        icons[kind] = icon
      end
      if icon.width > 0 then
        if cells > 0 then
          chunks[#chunks + 1] = { " " }
          cells = cells + 1
        end
        chunks[#chunks + 1] = { icon.glyph, style[1] }
        cells = cells + icon.width
      end
    end
    if cells > 0 then
      return chunks, cells
    end
  end
end

---Render supplied tree rows into an existing window and return the text width (nil with wrap).
---Entry rows supply name, path, depth, and optional directory, expanded, link, and id fields.
---Other rows supply display text, an optional highlight group, and root=true to clip at the start.
---Marks are keyed by row.id or row.path and supply kind, optional badge text, and optional icon kinds.
---The renderer fills in byte columns name_col and name_end for named rows.
function M.render(win, rows, opts)
  opts = opts or {}
  local config = require("file_tools.config").options.tree
  require("file_tools.theme").setup()
  local width, buf = M.width(win), api.nvim_win_get_buf(win)
  local cursor = opts.cursor or api.nvim_win_get_cursor(win)
  local indent = opts.indent or config.indent
  local mode = opts.git_badges
  if mode == nil then
    mode = config.git_badges
  end
  local shared = package.loaded["theme_tools.icons"]
  shared = type(shared) == "table" and type(shared.get) == "function" and shared or nil
  local devicons
  if config.icons and not shared then
    local ok, provider = pcall(require, "nvim-web-devicons")
    devicons = ok and provider or nil
  end

  local lines, decorations, status_icons = {}, {}, {}
  for index, node in ipairs(rows) do
    local text, group = node.text, node.group
    local icon, icon_group, icon_col
    local mark = not node.error and opts.marks and opts.marks[node.id or node.path]
    local chunks, cells
    if node.name then
      local prefix = string.rep(" ", indent * node.depth)
      group = node.directory and "FileToolsDirectory" or node.link and "FileToolsSymlink" or "FileToolsFile"
      if config.icons then
        icon, icon_group = file_icon(node, group, shared, devicons)
      end
      if not icon and node.directory and node.disclosure then
        prefix = prefix .. (node.expanded and "▾ " or "▸ ")
      end
      icon_col = #prefix
      local name = vim.fn.strtrans(node.name)
      node.name_col = icon_col + (icon and #icon + 1 or 0)
      node.name_end = node.name_col + #name
      text = prefix .. (icon and icon .. " " or "") .. name .. (node.link and " →" or "")
      if mark then
        chunks, cells = badges(mark, mode, shared, status_icons)
        if width and chunks and width <= cells + 1 then
          chunks, cells = nil, nil
        end
      end
    end
    local retained = #text
    if width then
      if node.root then
        text = clip(text, width, { side = "start" })
        retained = #text
      elseif node.name then
        local available = chunks and width - cells - 1 or width
        local _
        text, _, retained = clip(text, available)
      end
    end
    lines[index] = text
    decorations[index] = {
      group = group,
      retained = retained,
      icon = icon,
      icon_col = icon_col,
      icon_group = icon_group,
      status_group = mark and status_styles[mark.kind][1],
      chunks = chunks,
      cells = cells,
    }
  end

  local modifiable = vim.bo[buf].modifiable
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = modifiable
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for index, detail in ipairs(decorations) do
    local node, row = rows[index], index - 1
    local end_col = #lines[index]
    if detail.group then
      api.nvim_buf_set_extmark(buf, ns, row, 0, { end_col = end_col, hl_group = detail.group, priority = 100 })
    end
    if detail.icon and detail.icon_col < detail.retained then
      api.nvim_buf_set_extmark(buf, ns, row, detail.icon_col, {
        end_col = math.min(detail.icon_col + #detail.icon, detail.retained),
        hl_group = detail.icon_group,
        priority = 110,
      })
    end
    if detail.status_group then
      local first = node.name_col or 0
      local last = node.name_end and math.min(node.name_end, detail.retained) or end_col
      if first < last then
        api.nvim_buf_set_extmark(
          buf,
          ns,
          row,
          first,
          { end_col = last, hl_group = detail.status_group, priority = 105 }
        )
      end
    end
    if detail.chunks then
      if mode == "icons" and not width then
        -- Reserve space on the final screen row for the right-aligned icons.
        api.nvim_buf_set_extmark(buf, ns, row, end_col, {
          virt_text = { { string.rep(" ", detail.cells + 1) } },
          virt_text_pos = "inline",
        })
      end
      api.nvim_buf_set_extmark(buf, ns, row, end_col, {
        virt_text = detail.chunks,
        virt_text_pos = mode == "icons" and "right_align" or "inline",
      })
    end
  end

  local row = math.max(1, math.min(cursor[1], #rows))
  local retained = decorations[row] and decorations[row].retained or 0
  local col = cursor[2] or (rows[row] and rows[row].name_col) or 0
  api.nvim_win_set_cursor(win, { row, math.min(col, retained) })
  return width
end

return M
