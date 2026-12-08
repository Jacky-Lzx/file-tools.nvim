local api, uv = vim.api, vim.uv
local context = require("file_tools.context"):with_keymap_prefix("File tree")
local path = require("file_tools.path")
local preview = require("file_tools.preview")
local inputs = require("base_tools.input")
local keymaps = require("base_tools.keymap")
local split = require("base_tools.split")
local clip = require("base_tools.text").clip
local M = {}
local rename_input = inputs.new({ escape_to_normal = true })
local check_keymap = require("base_tools.context").checker(context, "tree.keymap")

--- Metadata for one rendered row, including the root and diagnostic rows.
---@class file_tools.TreeNode
---@field path? string Absolute path represented by the row.
---@field name? string Basename of a directory entry.
---@field depth? integer Indentation level. The root row uses -1.
---@field directory? boolean Whether the row represents a directory.
---@field link? boolean Whether the entry is a symbolic link.
---@field error? boolean Whether the row displays a scan error or entry limit warning.
---@field name_col? integer Zero-based byte column where the entry name begins.
---@field name_end? integer Exclusive byte column where the entry name ends.

---@class file_tools.TreeLine
---@field text string Unclipped display text.
---@field group string
---@field icon? { first: integer, last: integer, group: string }

---@class file_tools.TreeKeymapContext
---@field root string
---@field tab integer
---@field win integer
---@field buf integer
---@field node? file_tools.TreeNode Snapshot of the selected row.
---@field run fun(action: string): boolean Run a named tree action.

--- Runtime state of one open Files tree.
---@class file_tools.TreeState
---@field tab integer Neovim tabpage handle that owns the tree.
---@field split base_tools.Split Split that manages the tree window and scratch buffer.
---@field win integer Tree window ID.
---@field buf integer Tree buffer number.
---@field target_win integer Preferred window for opening files, validated before use.
---@field root string Absolute path of the displayed root directory.
---@field expanded table<string, boolean> Directory paths mapped to their expansion state.
---@field nodes file_tools.TreeNode[] Rendered rows indexed by one-based buffer line number.
---@field lines file_tools.TreeLine[] Display text and highlights indexed by buffer line number.
---@field render_width? integer Width used for truncation. Nil when wrap is enabled.
---@field show_hidden boolean Whether to display dotfiles.
---@field watchers table<string, uv.uv_fs_event_t> Filesystem watchers keyed by directory path.
---@field pending? boolean Whether a deferred refresh is queued.
---@field git? table Git status and pending refresh for the current tree root.
---@field clipboard? { path: string, cut: boolean } Source path and copy or cut mode for paste.
---@field preview? table Active preview state managed by file_tools.preview.
---@field preview_follow? boolean Resume the preview when moving from a directory to a file.

--- Open trees keyed by tabpage handle. The split's close callback removes its entry.
---@type table<integer, file_tools.TreeState>
local states = {}
local ns = api.nvim_create_namespace("file_tools.tree")

local function options()
  return require("file_tools.config").options.tree
end

local function valid(state)
  return state and state.split and state.split:valid()
end

local function report(err)
  context:notify(err, vim.log.levels.ERROR)
end

local function label(text)
  return vim.fn.strtrans(text)
end

local function text_width(state)
  if vim.wo[state.win].wrap then
    return nil
  end
  local win = vim.fn.getwininfo(state.win)[1]
  return win.width - win.textoff
end

local function render(state, width, row, col)
  local config = options()
  local git = config.git and state.git
  local marks = git and git.root == state.root and git.marks or {}
  local icon_badges = config.git_badges == "icons" and next(marks) and require("file_tools.tree_git").icon_badges()
  local lines, retained, badges = {}, {}, {}
  for index, line in ipairs(state.lines) do
    local text, last = line.text, #line.text
    local node = state.nodes[index]
    local mark = not node.error and marks[node.path]
    local chunks, cells
    if node.name and mark then
      if icon_badges then
        chunks, cells = icon_badges(mark)
      elseif config.git_badges == true and mark.badge then
        chunks, cells = { { " " .. mark.badge, mark.group } }, 2
      end
    end
    local badge = chunks and (not width or width > cells + 1)
    if badge then
      badges[index] = { chunks = chunks, cells = cells }
    end
    if width then
      if index == 1 then
        text = clip(text, width, { side = "start" })
        last = #text
      elseif node.name then
        local _
        local available = badge and width - cells - 1 or width
        text, _, last = clip(text, available)
      end
    end
    lines[index], retained[index] = text, last
  end

  vim.bo[state.buf].modifiable = true
  api.nvim_buf_set_lines(state.buf, 0, -1, false, lines)
  vim.bo[state.buf].modifiable = false
  api.nvim_buf_clear_namespace(state.buf, ns, 0, -1)

  for index, line in ipairs(state.lines) do
    api.nvim_buf_set_extmark(state.buf, ns, index - 1, 0, {
      end_col = #lines[index],
      hl_group = line.group,
      priority = 100,
    })

    local icon = line.icon
    if icon and icon.first < retained[index] then
      api.nvim_buf_set_extmark(state.buf, ns, index - 1, icon.first, {
        end_col = math.min(icon.last, retained[index]),
        hl_group = icon.group,
        priority = 110,
      })
    end

    local node = state.nodes[index]
    local mark = not node.error and marks[node.path]
    if mark then
      local first = node.name_col or 0
      local last = node.name_end and math.min(node.name_end, retained[index]) or #lines[index]
      if first < last then
        api.nvim_buf_set_extmark(state.buf, ns, index - 1, first, {
          end_col = last,
          hl_group = mark.group,
          priority = 105,
        })
      end
    end

    local badge = badges[index]
    if badge then
      local end_col = #lines[index]
      if icon_badges and not width then
        -- Reserve space on the final screen row so the icons cannot cover the wrapped filename.
        api.nvim_buf_set_extmark(state.buf, ns, index - 1, end_col, {
          virt_text = { { string.rep(" ", badge.cells + 1) } },
          virt_text_pos = "inline",
        })
      end
      api.nvim_buf_set_extmark(state.buf, ns, index - 1, end_col, {
        virt_text = badge.chunks,
        virt_text_pos = icon_badges and "right_align" or "inline",
      })
    end
  end

  api.nvim_win_set_cursor(state.win, { row, math.min(col, retained[row]) })
  state.render_width = width
end

local function queue_git(state)
  if not options().git or not valid(state) then
    return
  end

  local git = state.git
  if not git or git.root ~= state.root then
    git = { root = state.root }
    state.git = git
  end
  git.dirty = true
  if git.pending then
    return
  end
  git.pending = true

  local function current()
    return valid(state) and state.git == git and state.root == git.root and options().git
  end

  vim.defer_fn(function()
    git.dirty = false
    if not current() then
      git.pending = false
      return
    end
    require("file_tools.tree_git").read(git.root, function(repo, marks)
      git.pending = false
      if not current() then
        return
      end
      if git.dirty then
        queue_git(state)
        return
      end
      local redraw = not vim.deep_equal(git.marks, marks)
      git.repo, git.marks = repo, marks
      if redraw then
        local cursor = api.nvim_win_get_cursor(state.win)
        render(state, text_width(state), cursor[1], cursor[2])
      end
    end)
  end, 60)
end

local function update_width()
  local state = states[api.nvim_get_current_tabpage()]
  if not valid(state) or not state.nodes[1] then
    return
  end
  local width = text_width(state)
  if width ~= state.render_width then
    local cursor = api.nvim_win_get_cursor(state.win)
    render(state, width, cursor[1], cursor[2])
  end
end

local function selected(state)
  if not valid(state) then
    return
  end
  return state.nodes[api.nvim_win_get_cursor(state.win)[1]]
end

local function stop_watchers(state)
  for _, watcher in pairs(state.watchers) do
    watcher:stop()
    if not watcher:is_closing() then
      watcher:close()
    end
  end
  state.watchers = {}
end

local function queue_refresh(state)
  if state.pending or not valid(state) then
    return
  end

  state.pending = true
  vim.defer_fn(function()
    state.pending = false
    if valid(state) then
      M.refresh(state)
    end
  end, 60)
end

local function watch(state, directories)
  for name, watcher in pairs(state.watchers) do
    if not directories[name] then
      watcher:stop()
      if not watcher:is_closing() then
        watcher:close()
      end
      state.watchers[name] = nil
    end
  end

  local count = vim.tbl_count(state.watchers)
  for name in pairs(directories) do
    if count >= 64 then
      break
    end

    if not state.watchers[name] then
      local watcher = uv.new_fs_event()
      if watcher then
        local ok = watcher:start(
          name,
          {},
          vim.schedule_wrap(function()
            queue_refresh(state)
            queue_git(state)
          end)
        )

        if ok then
          state.watchers[name], count = watcher, count + 1
        else
          watcher:close()
        end
      end
    end
  end
end

function M.refresh(state, focus_path)
  state = state or states[api.nvim_get_current_tabpage()]
  if not valid(state) then
    return
  end

  local old = selected(state)
  focus_path = focus_path or (old and old.path)
  local lines, nodes, directories = {}, {}, {}
  local config = options()
  if config.git then
    if not state.git or state.git.root ~= state.root then
      queue_git(state)
    end
  else
    state.git = nil
  end
  local limit, truncated = config.max_entries, false
  local indent = string.rep(" ", config.indent)
  local icons_enabled = config.icons
  local shared = icons_enabled and package.loaded["theme_tools.icons"]
  shared = type(shared) == "table" and type(shared.get) == "function" and shared or nil
  local ascii = shared and shared.current() == "ascii"
  local devicons
  if icons_enabled and not shared then
    local ok, provider = pcall(require, "nvim-web-devicons")
    if ok then
      devicons = provider
    end
  end

  local function append(node, text, group, icon)
    nodes[#nodes + 1] = node
    lines[#lines + 1] = { text = text, group = group, icon = icon }
  end

  append({ path = state.root, directory = true, depth = -1 }, label(state.root), "FileToolsRoot")

  local function walk(directory, depth)
    if #nodes >= limit then
      truncated = true
      return
    end

    local prefix = string.rep(indent, depth)
    local scan, err = uv.fs_scandir(directory)
    if not scan then
      append({ path = directory, error = true, depth = depth }, prefix .. "! " .. label(err), "FileToolsError")
      return
    end

    directories[directory] = true
    local children = {}
    while true do
      local name, kind = uv.fs_scandir_next(scan)
      if not name then
        break
      end

      if state.show_hidden or name:sub(1, 1) ~= "." then
        if #children >= limit - #nodes then
          truncated = true
          break
        end

        children[#children + 1] = {
          name = name,
          path = vim.fs.joinpath(directory, name),
          directory = kind == "directory",
          link = kind == "link",
          depth = depth,
        }
      end
    end

    table.sort(children, function(a, b)
      if a.directory ~= b.directory then
        return a.directory
      end

      return a.name:lower() == b.name:lower() and a.name < b.name or a.name:lower() < b.name:lower()
    end)

    for _, child in ipairs(children) do
      if #nodes >= limit then
        truncated = true
        break
      end

      local expanded = state.expanded[child.path]
      local icon, icon_group
      if icons_enabled then
        if shared then
          icon, icon_group = shared.get(child.directory and "directory" or "file", child.path)
          if child.directory and expanded and icon ~= "" then
            icon = ascii and "D" or ""
          end
        elseif child.directory then
          icon = expanded and "" or ""
          icon_group = "FileToolsDirectory"
        elseif devicons then
          icon, icon_group = devicons.get_icon(child.name, nil, { default = true, strict = true })
        end

        icon = icon or ""
        icon = icon ~= "" and icon or nil
        icon_group = icon_group or (child.link and "FileToolsSymlink" or "FileToolsFile")
      end

      child.name_col = #prefix + (icon and #icon + 1 or 0)
      local name = label(child.name)
      child.name_end = child.name_col + #name

      append(
        child,
        prefix .. (icon and icon .. " " or "") .. name .. (child.link and " →" or ""),
        child.directory and "FileToolsDirectory" or child.link and "FileToolsSymlink" or "FileToolsFile",
        icon and { first = #prefix, last = #prefix + #icon, group = icon_group }
      )

      if child.directory and expanded then
        walk(child.path, depth + 1)
      end
    end
  end

  walk(state.root, 0)

  if truncated then
    append({ error = true }, "… entry limit reached; narrow the root", "FileToolsWarn")
  end

  local row = math.min(api.nvim_win_get_cursor(state.win)[1], #nodes)
  for index, node in ipairs(nodes) do
    if node.path == focus_path then
      row = index
      break
    end
  end

  local node = nodes[row]
  state.nodes, state.lines = nodes, lines
  render(state, text_width(state), row, node.name_col or 0)
  watch(state, directories)
  preview.update(state, node)
end

local function reveal(state, name)
  if not name or name == "" or not path.contains(state.root, name) then
    return
  end

  local directory = vim.fs.dirname(name)
  while path.contains(state.root, directory) do
    state.expanded[directory] = true
    if directory == state.root then
      break
    end
    directory = vim.fs.dirname(directory)
  end

  M.refresh(state, name)
  return true
end

local function file_window(state)
  local candidates = { state.target_win or 0, vim.fn.win_getid(vim.fn.winnr("#")) }
  vim.list_extend(candidates, api.nvim_tabpage_list_wins(state.tab))
  -- Prefer editors; unlocked scratch windows (such as a start screen) are
  -- fallback targets. Window protection is native and independent of filetype.
  for _, kind in ipairs({ "", "nofile" }) do
    for _, win in ipairs(candidates) do
      if
        win ~= 0
        and win ~= state.win
        and api.nvim_win_is_valid(win)
        and api.nvim_win_get_tabpage(win) == state.tab
        and api.nvim_win_get_config(win).relative == ""
        and not vim.wo[win].winfixbuf
        and not vim.wo[win].previewwindow
        and vim.bo[api.nvim_win_get_buf(win)].buftype == kind
      then
        return win
      end
    end
  end
end

local function target_window(state, mode)
  local win = file_window(state)
  api.nvim_set_current_win(win or state.win)
  if mode then
    local commands = { split = "split", vsplit = "vsplit", tab = "tabnew" }
    local command = commands[mode]
    if not win or vim.bo.buftype ~= "" then
      command = mode == "split" and "new" or mode == "vsplit" and "vnew" or "tabnew"
    end
    vim.cmd("rightbelow " .. command)
  elseif not win then
    vim.cmd("rightbelow vnew")
  end
  win = api.nvim_get_current_win()
  if mode ~= "tab" then
    state.target_win = win
  end
  return win
end

local function open_node(state, mode)
  local node = selected(state)
  if not node or node.error then
    return
  end
  if node.directory then
    state.expanded[node.path] = not state.expanded[node.path]
    M.refresh(state)
    return true
  end
  local ok, err = pcall(function()
    target_window(state, mode)
    vim.cmd.edit(vim.fn.fnameescape(node.path))
    if mode ~= "tab" then
      state.target_win = api.nvim_get_current_win()
    end
  end)
  if not ok then
    report(err)
  end
  return ok
end

local function operate(state, action)
  local node = selected(state)
  if not node or node.error then
    return
  end

  local captured = node.path
  local ops = require("file_tools.operations")

  local function input(opts, callback)
    opts.context, opts.completion = context, "file"
    local controller = action == "rename" and rename_input or inputs
    controller.open(opts, function(value)
      if not value or value == "" then
        return
      end

      local ok, err = callback(value)
      if not ok then
        report(err)
      end

      if valid(state) then
        M.refresh(state)
      end
    end)
  end

  if action == "create" then
    local root = state.root
    local parent = node.directory and captured or vim.fs.dirname(captured)
    local relative = path.relative(root, parent) or parent
    input({
      prompt = "Create (trailing / for dir): ",
      default = relative == "." and "" or relative .. "/",
      completion_cwd = root,
    }, function(value)
      local ok, destination = pcall(path.absolute, value, root)
      if not ok then
        return nil, destination
      end
      return ops.create(destination, { directory = value:sub(-1) == "/" })
    end)
  elseif captured == state.root then
    report("select a child of the root")
    return false
  elseif action == "rename" then
    local root = state.root
    local relative = path.relative(root, captured) or captured
    if vim.startswith(relative, "~") then
      relative = "./" .. relative
    end
    input({
      prompt = "Rename: ",
      default = path.rename_default(relative, node.directory),
      completion_cwd = root,
      position = "cursor",
      hints = true,
      validate = function(value)
        local event, err = ops.check_rename(captured, value, root)
        return event ~= nil or err
      end,
    }, function(value)
      local checked, failure = ops.check_rename(captured, value, root)
      if not checked then
        return nil, failure
      end

      if checked.path == checked.to then
        return checked
      end

      local event, err = ops.rename(checked.path, checked.to)
      if event and valid(state) then
        reveal(state, event.to)
      end
      return event, err
    end)
  elseif action == "delete" then
    require("base_tools.select").confirm({
      context = context,
      prompt = "Permanently delete " .. label(captured) .. "?",
    }, function(accepted)
      if not accepted or not valid(state) then
        return
      end

      local event, err = ops.delete(captured, { recursive = true })
      if not event then
        report(err)
      end

      if valid(state) then
        M.refresh(state)
      end
    end)
  end
  return true
end

local function parent_node(state)
  local node = selected(state)
  if not node or node.error then
    return
  end
  if node.directory and state.expanded[node.path] then
    state.expanded[node.path] = nil
    M.refresh(state)
  else
    M.refresh(state, vim.fs.dirname(node.path))
  end
  return true
end

local function copy_selected_path(state, relative)
  local node = selected(state)
  if not node or not node.path then
    return false
  end

  local value = node.path
  if relative then
    value = path.relative(state.root, value)
    if not value then
      return false
    end
  end

  vim.fn.setreg('"', value)
  vim.fn.setreg("+", value)
  context:notify("Copied " .. label(value), vim.log.levels.INFO)
  return true
end

local actions = {
  close = {
    keys = { "q" },
    desc = "Close file tree",
    run = function(state)
      M.close(state.tab)
      return true
    end,
  },
  preview = {
    keys = { "<Tab>" },
    desc = "Preview selected file once",
    run = function(state)
      return preview.open(state, selected(state))
    end,
  },
  toggle_preview = {
    keys = { "P" },
    desc = "Toggle persistent file preview",
    run = function(state)
      return preview.toggle(state, selected(state))
    end,
  },
  close_preview = {
    keys = { "<Esc>" },
    desc = "Close file preview",
    run = function(state)
      return preview.close(state)
    end,
  },
  open = {
    keys = { "<CR>", "l", "<2-LeftMouse>" },
    desc = "Open file or toggle directory",
    run = function(state)
      return open_node(state)
    end,
  },
  open_external = {
    keys = { "go" },
    desc = "Open selected file with the system application",
    run = function(state)
      local node = selected(state)
      if not node or node.error or node.directory or not node.path then
        return
      end

      local ok, err = require("file_tools.opener").open_target(node.path)
      if not ok then
        report(err)
      end
      return ok
    end,
  },
  parent = {
    keys = { "h" },
    desc = "Collapse directory or select parent",
    run = function(state)
      return parent_node(state)
    end,
  },
  open_vsplit = {
    keys = { "s" },
    desc = "Open file in vertical split",
    run = function(state)
      return open_node(state, "vsplit")
    end,
  },
  open_split = {
    keys = { "S" },
    desc = "Open file in horizontal split",
    run = function(state)
      return open_node(state, "split")
    end,
  },
  open_tab = {
    keys = { "t" },
    desc = "Open file in new tab",
    run = function(state)
      return open_node(state, "tab")
    end,
  },
  create = {
    keys = { "a" },
    desc = "Create file or directory",
    run = function(state)
      return operate(state, "create")
    end,
  },
  rename = {
    keys = { "r" },
    desc = "Move or rename file",
    run = function(state)
      return operate(state, "rename")
    end,
  },
  delete = {
    keys = { "d" },
    desc = "Delete file or directory",
    run = function(state)
      return operate(state, "delete")
    end,
  },
  refresh = {
    keys = { "R" },
    desc = "Refresh file tree",
    run = function(state)
      M.refresh(state)
      queue_git(state)
      return true
    end,
  },
  toggle_hidden = {
    keys = { "." },
    desc = "Toggle hidden files",
    run = function(state)
      state.show_hidden = not state.show_hidden
      M.refresh(state)
      return true
    end,
  },
  parent_root = {
    keys = { "-" },
    desc = "Use parent directory as tree root",
    run = function(state)
      state.root = vim.fs.dirname(state.root)
      M.refresh(state)
      return true
    end,
  },
  set_root = {
    keys = { "C" },
    desc = "Use selected directory as tree root",
    run = function(state)
      local node = selected(state)
      if node and node.directory then
        state.root = node.path
        M.refresh(state)
        return true
      end
    end,
  },
  reveal = {
    keys = { "f" },
    desc = "Reveal current file in tree",
    run = function(state)
      local win = file_window(state)
      if not win then
        return false
      end
      return reveal(state, api.nvim_buf_get_name(api.nvim_win_get_buf(win)))
    end,
  },
  copy = {
    keys = { "y" },
    desc = "Copy selected file",
    run = function(state)
      local node = selected(state)
      if node and node.path then
        state.clipboard = { path = node.path, cut = false }
        context:notify("copied path")
        return true
      end
    end,
  },
  cut = {
    keys = { "x" },
    desc = "Cut selected file",
    run = function(state)
      local node = selected(state)
      if node and node.path and node.path ~= state.root then
        state.clipboard = { path = node.path, cut = true }
        context:notify("cut path")
        return true
      end
    end,
  },
  paste = {
    keys = { "p" },
    desc = "Paste file",
    run = function(state)
      local node, clip = selected(state), state.clipboard
      if not node or not node.path or not clip then
        return
      end
      local destination = (node.directory and node.path or vim.fs.dirname(node.path))
        .. "/"
        .. vim.fs.basename(clip.path)
      local event, err = require("file_tools.operations")[clip.cut and "rename" or "copy"](clip.path, destination)
      if event then
        if clip.cut then
          state.clipboard = nil
        end
        reveal(state, destination)
        return true
      end
      report(err)
    end,
  },
  copy_path = {
    keys = { "gY" },
    desc = "Copy absolute path to clipboard",
    run = function(state)
      return copy_selected_path(state, false)
    end,
  },
  copy_relative_path = {
    keys = { "gy" },
    desc = "Copy path relative to the tree root",
    run = function(state)
      return copy_selected_path(state, true)
    end,
  },
  help = {
    keys = { "?" },
    desc = "Show file tree help",
    run = function(_, bindings)
      local lines = { "Tree keymaps" }
      local search_mapped = false
      for _, binding in ipairs(bindings) do
        lines[#lines + 1] = binding.lhs .. "  " .. binding.desc
        search_mapped = search_mapped or binding.lhs == "/"
      end
      if not search_mapped then
        lines[#lines + 1] = "/  Search filenames with Neovim's normal search"
      end
      context:notify(table.concat(lines, "\n"), vim.log.levels.INFO)
      return true
    end,
  },
}

local defaults = {}
for name, action in pairs(actions) do
  for _, key in ipairs(action.keys) do
    defaults[key] = name
  end
end

local function resolve_keymap(overrides)
  local bindings = keymaps.resolve_config(overrides, {
    name = "tree.keymap",
    context = context,
    defaults = defaults,
    actions = actions,
    check_aliases = true,
  })
  for _, binding in ipairs(bindings) do
    local prefix = "tree.keymap[" .. binding.lhs .. "]"
    check_keymap(#binding.actions > 0, prefix .. " must contain a nonempty action list")
    check_keymap(binding.desc ~= "", prefix .. ".desc must be nonempty")
    if not binding.desc then
      local descriptions = vim.tbl_map(function(action)
        return type(action) == "string" and actions[action].desc or "Custom action"
      end, binding.actions)
      binding.desc = table.concat(descriptions, " / ")
    end
  end
  return bindings
end

function M.validate_keymap(overrides)
  resolve_keymap(overrides)
  return true
end

local function map(state, bindings)
  local function run(name)
    local action = check_keymap(actions[name], "unknown action: " .. tostring(name))
    return valid(state) and action.run(state, bindings) == true or false
  end

  for _, binding in ipairs(bindings) do
    state.split:map("n", binding.lhs, function()
      for _, action in ipairs(binding.actions) do
        if not valid(state) then
          return
        end
        local handled
        if type(action) == "string" then
          handled = run(action)
        else
          ---@type file_tools.TreeKeymapContext
          local callback_context = {
            root = state.root,
            tab = state.tab,
            win = state.win,
            buf = state.buf,
            node = vim.deepcopy(selected(state)),
            run = run,
          }
          local ok
          ok, handled = pcall(action, callback_context)
          if not ok then
            report(handled)
            return
          end
        end
        if handled == true then
          return
        end
      end
    end, { silent = true, nowait = true, desc = binding.desc })
  end
end

function M.open(opts)
  if vim.fn.exists("#FileToolsTree") == 0 then
    M.setup()
  end

  opts = opts or {}
  local tab, current = api.nvim_get_current_tabpage(), api.nvim_get_current_win()
  local state = states[tab]

  if valid(state) then
    if opts.root then
      local root = path.absolute(opts.root)
      assert(uv.fs_stat(root) and uv.fs_stat(root).type == "directory", "invalid tree root: " .. root)
      state.root = root
    end

    if opts.reveal then
      reveal(state, path.absolute(opts.reveal))
    else
      M.refresh(state)
    end

    if opts.focus ~= false then
      api.nvim_set_current_win(state.win)
    end

    return state
  end

  local root = path.absolute(opts.root or vim.fn.getcwd())
  assert(uv.fs_stat(root) and uv.fs_stat(root).type == "directory", "invalid tree root: " .. root)

  local config = options()
  local bindings = resolve_keymap(config.keymap)

  state = {
    tab = tab,
    root = root,
    expanded = {},
    watchers = {},
    nodes = {},
    lines = {},
    show_hidden = config.show_hidden,
    target_win = current,
  }

  local view = split.open({
    context = context,
    enter = opts.focus ~= false,
    config = { split = config.side, win = -1, width = config.width },
    buf_options = { name = "file-tools://tree/" .. tab, swapfile = false, undolevels = -1 },
    win_options = {
      number = false,
      relativenumber = false,
      signcolumn = "no",
      statuscolumn = "",
      wrap = false,
      linebreak = false,
      sidescrolloff = 0,
      cursorline = true,
      winfixwidth = true,
      winfixbuf = true,
      foldcolumn = "0",
      spell = false,
      list = false,
      winhighlight = "Normal:FileToolsNormal,NormalNC:FileToolsNormal,CursorLine:FileToolsCursorLine,WinSeparator:FileToolsWinSeparator",
    },

    on_buffer = function(buf)
      vim.b[buf].ui_tools_winbar = { text = "Files", align = "center" }
      vim.b[buf].ui_tools_statusline = "file-tools"
      vim.bo[buf].filetype = "file-tools"
    end,

    on_close = function()
      if states[tab] == state then
        states[tab] = nil
      end

      stop_watchers(state)
      preview.close(state)
    end,
  })

  state.split, state.win, state.buf = view, view.win, view.buf
  states[tab] = state

  local ok, err = pcall(function()
    map(state, bindings)

    api.nvim_create_autocmd({ "WinLeave", "BufLeave" }, {
      buffer = state.buf,
      callback = function()
        preview.close(state)
      end,
    })

    api.nvim_create_autocmd("CursorMoved", {
      buffer = state.buf,
      callback = function()
        preview.update(state, selected(state))
      end,
    })

    if opts.reveal then
      reveal(state, path.absolute(opts.reveal))
    end

    M.refresh(state)
  end)

  if not ok then
    view:close()
    error(err, 0)
  end

  return state
end

function M.close(tab)
  tab = tab or api.nvim_get_current_tabpage()
  local state = states[tab]
  if state then
    state.split:close()
  end
end

function M.toggle(opts)
  if valid(states[api.nvim_get_current_tabpage()]) then
    M.close()
  else
    opts = vim.tbl_extend("force", { focus = false }, opts or {})
    if options().follow and opts.reveal == nil and vim.bo.buftype == "" and api.nvim_buf_get_name(0) ~= "" then
      return M.find(opts)
    end
    return M.open(opts)
  end
end

function M.find(opts)
  opts = vim.tbl_extend("force", {}, opts or {}, { reveal = api.nvim_buf_get_name(0) })
  if opts.reveal == "" then
    opts.reveal = nil
  end
  local state = states[api.nvim_get_current_tabpage()]
  if
    opts.reveal
    and not path.contains(
      state and state.root or path.absolute(opts.root or vim.fn.getcwd()),
      path.absolute(opts.reveal)
    )
  then
    opts.root = vim.fs.dirname(opts.reveal)
  end
  return M.open(opts)
end

--- Return the open Files tree state for the current tabpage, if present.
---@return file_tools.TreeState?
function M.state()
  return states[api.nvim_get_current_tabpage()]
end

function M.setup()
  require("file_tools.theme").setup()
  local group = api.nvim_create_augroup("FileToolsTree", { clear = true })

  api.nvim_create_autocmd({ "WinResized", "TabEnter" }, {
    group = group,
    callback = update_width,
  })

  api.nvim_create_autocmd("OptionSet", {
    group = group,
    pattern = "wrap",
    callback = update_width,
  })

  api.nvim_create_autocmd("BufEnter", {
    group = group,
    callback = function(ev)
      local state = states[api.nvim_get_current_tabpage()]
      if state and state.buf == ev.buf then
        queue_git(state)
      end
      if valid(state) and vim.bo[ev.buf].buftype == "" then
        state.target_win = api.nvim_get_current_win()
        if options().follow then
          reveal(state, api.nvim_buf_get_name(ev.buf))
        end
      end
    end,
  })

  api.nvim_create_autocmd("User", {
    group = group,
    pattern = "FileToolsChanged",
    callback = function(ev)
      for _, state in pairs(states) do
        if ev.data.kind == "Rename" then
          state.root = path.remap(state.root, ev.data.path, ev.data.to)
          local expanded = {}
          for name, value in pairs(state.expanded) do
            expanded[path.remap(name, ev.data.path, ev.data.to)] = value
          end
          state.expanded = expanded
        end
        queue_refresh(state)
        queue_git(state)
      end
    end,
  })

  api.nvim_create_autocmd("BufWritePost", {
    group = group,
    callback = function(ev)
      local name = api.nvim_buf_get_name(ev.buf)
      for _, state in pairs(states) do
        local git = state.git
        if git and (path.contains(state.root, name) or (git.repo and path.contains(git.repo, name))) then
          queue_git(state)
        end
      end
    end,
  })

  api.nvim_create_autocmd("FocusGained", {
    group = group,
    callback = function()
      for _, state in pairs(states) do
        queue_git(state)
      end
    end,
  })

  api.nvim_create_autocmd("User", {
    group = group,
    pattern = "GitToolsWorktreeChanged",
    callback = function(ev)
      local root = ev.data and ev.data.root
      for _, state in pairs(states) do
        local git = state.git
        if not root or not git or not git.repo or root == git.repo then
          queue_git(state)
        end
      end
    end,
  })

  api.nvim_create_autocmd("User", {
    group = group,
    pattern = { "ThemeToolsReady", "ThemeToolsIconsChanged" },
    callback = function()
      for _, state in pairs(states) do
        queue_refresh(state)
      end
    end,
  })

  api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      for _, state in pairs(states) do
        stop_watchers(state)
      end
    end,
  })
end

function M.dispose()
  for _, tab in ipairs(vim.tbl_keys(states)) do
    M.close(tab)
  end
  pcall(api.nvim_del_augroup_by_name, "FileToolsTree")
end

return M
