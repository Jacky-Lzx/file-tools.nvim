local h = dofile("tests/helpers.lua")
local api = vim.api
require("file_tools").setup({ tree = { show_hidden = false } })
local input = require("base_tools.input")
local new_input, rename_input = input.new, {}
input.new = function(adapter)
  h.eq(true, adapter.escape_to_normal)
  return rename_input
end
local tree = require("file_tools.tree")
input.new = new_input
h.write(h.root .. "/b.txt")
h.write(h.root .. "/a.txt")
h.write(h.root .. "/.hidden")
h.write(h.root .. "/src/child.lua")

local function key(key)
  local callback = vim.fn.maparg(key, "n", false, true).callback
  assert(callback, "missing mapping: " .. key)
  callback()
end

local function select(state, name)
  for row, node in ipairs(state.nodes) do
    if node.path == name then
      api.nvim_win_set_cursor(state.win, { row, 0 })
      return
    end
  end
  error("missing node " .. name)
end

h.test("toggle preserves editor focus and cursor without entering the tree", function()
  local origin = api.nvim_get_current_win()
  api.nvim_buf_set_lines(0, 0, -1, false, { "first line", "second line", "third line" })
  api.nvim_win_set_cursor(origin, { 2, 4 })
  local entered = {}
  local autocmd = api.nvim_create_autocmd({ "WinEnter", "BufEnter" }, {
    callback = function()
      entered[#entered + 1] = api.nvim_get_current_win()
    end,
  })
  local state = tree.toggle({ root = h.root })
  h.eq(origin, api.nvim_get_current_win())
  h.eq({ 2, 4 }, api.nvim_win_get_cursor(origin))
  h.eq({}, entered)
  h.eq(origin, state.target_win)
  assert(api.nvim_win_is_valid(state.win))
  tree.toggle()
  h.eq(nil, tree.state())
  h.eq(origin, api.nvim_get_current_win())
  h.eq({ 2, 4 }, api.nvim_win_get_cursor(origin))
  api.nvim_del_autocmd(autocmd)

  state = tree.toggle({ root = h.root, focus = true })
  h.eq(state.win, api.nvim_get_current_win())
  h.eq("[File tree] Close file tree", vim.fn.maparg("q", "n", false, true).desc)
  tree.close()
  vim.bo.modified = false
end)

h.test("toggle reveals the current file while preserving editor focus", function()
  local origin = api.nvim_get_current_win()
  vim.cmd.edit(h.root .. "/src/child.lua")
  api.nvim_win_set_cursor(origin, { 1, 3 })
  for _ = 1, 2 do
    local state = tree.toggle({ root = h.root })
    h.eq(h.root .. "/src/child.lua", state.nodes[api.nvim_win_get_cursor(state.win)[1]].path)
    h.eq(true, state.expanded[h.root .. "/src"])
    h.eq(origin, api.nvim_get_current_win())
    h.eq({ 1, 3 }, api.nvim_win_get_cursor(origin))
    tree.toggle()
  end

  vim.cmd.edit(h.root .. "/a.txt")
  local state = tree.toggle({ root = h.root .. "/src" })
  h.eq(h.root, state.root)
  h.eq(h.root .. "/a.txt", state.nodes[api.nvim_win_get_cursor(state.win)[1]].path)
  h.eq(origin, api.nvim_get_current_win())
  tree.close()

  require("file_tools").setup({ tree = { follow = false } })
  state = tree.toggle({ root = h.root })
  h.eq(h.root, state.nodes[api.nvim_win_get_cursor(state.win)[1]].path)
  tree.close()
  require("file_tools").setup({})
end)

h.test("tree clears inherited gutters without changing the editor", function()
  local origin = api.nvim_get_current_win()
  local inherited = {
    statuscolumn = "%s%=%l  ",
    number = true,
    relativenumber = true,
    signcolumn = "yes:2",
    foldcolumn = "2",
  }
  for name, value in pairs(inherited) do
    vim.wo[origin][name] = value
  end
  local state = tree.open({ root = h.root })
  h.eq("", vim.wo[state.win].statuscolumn)
  h.eq(false, vim.wo[state.win].number)
  h.eq(false, vim.wo[state.win].relativenumber)
  h.eq("no", vim.wo[state.win].signcolumn)
  h.eq("0", vim.wo[state.win].foldcolumn)
  h.eq(true, vim.wo[state.win].winfixbuf)
  local replacement = api.nvim_create_buf(false, true)
  assert(not pcall(api.nvim_win_set_buf, state.win, replacement), "tree accepted an unrelated buffer")
  h.eq(state.buf, api.nvim_win_get_buf(state.win))
  api.nvim_buf_delete(replacement, { force = true })
  for name, value in pairs(inherited) do
    h.eq(value, vim.wo[origin][name])
  end
  tree.close()
end)

h.test("tree sorts directories first, hides dotfiles and folds lazily", function()
  local state = tree.open({ root = h.root })
  h.eq("src", state.nodes[2].name)
  h.eq("a.txt", state.nodes[3].name)
  h.eq(4, #state.nodes)
  select(state, h.root .. "/src")
  key("l")
  h.eq("child.lua", state.nodes[3].name)
  key("h")
  h.eq(4, #state.nodes)
  key(".")
  h.eq(".hidden", state.nodes[3].name)
end)

h.test("create, rename, delete and cancelled prompts", function()
  local state = tree.state()
  local select_window = require("base_tools.select")
  local open_input, open_select = input.open, select_window.open
  input.open = function(opts, callback)
    h.eq("file", opts.completion)
    h.eq(h.root, opts.completion_cwd)
    h.eq("", opts.default)
    callback("created.txt")
  end
  select(state, h.root)
  key("a")
  assert(vim.uv.fs_stat(h.root .. "/created.txt"))
  select(state, h.root .. "/created.txt")
  rename_input.open = function(_, callback)
    callback(nil)
  end
  key("r")
  assert(vim.uv.fs_stat(h.root .. "/created.txt"))
  rename_input.open = function(_, callback)
    callback("renamed.txt")
  end
  key("r")
  assert(vim.uv.fs_stat(h.root .. "/renamed.txt"))
  select(state, h.root .. "/renamed.txt")
  local answer
  select_window.open = function(opts, callback)
    h.eq("Permanently delete " .. h.root .. "/renamed.txt?", opts.prompt)
    h.eq({ { label = "Yes", key = "y" }, { label = "No", key = "n" } }, opts.choices)
    h.eq(2, opts.default)
    callback(answer)
  end
  key("d")
  assert(vim.uv.fs_stat(h.root .. "/renamed.txt"))
  answer = 2
  key("d")
  assert(vim.uv.fs_stat(h.root .. "/renamed.txt"))
  answer = 1
  key("d")
  assert(not vim.uv.fs_stat(h.root .. "/renamed.txt"))
  input.open, select_window.open = open_input, open_select
  rename_input.open = nil
end)

h.test("create shows a tree-relative directory and accepts absolute destinations", function()
  local state = tree.state()
  select(state, h.root .. "/src")
  local open_input = input.open
  local destinations = { "src/created/", h.root .. "/absolute.txt" }
  input.open = function(opts, callback)
    h.eq("src/", opts.default)
    h.eq(h.root, opts.completion_cwd)
    callback(table.remove(destinations, 1))
  end
  key("a")
  key("a")
  input.open = open_input
  h.eq("directory", vim.uv.fs_stat(h.root .. "/src/created").type)
  h.eq("file", vim.uv.fs_stat(h.root .. "/absolute.txt").type)
  assert(vim.uv.fs_rmdir(h.root .. "/src/created"))
  assert(vim.uv.fs_unlink(h.root .. "/absolute.txt"))
end)

h.test("rename selects the basename and retains path/suffix without a global provider", function()
  local path = require("file_tools.path")
  for _, case in ipairs({
    { "main.lua", "main", ".lua" },
    { ".gitignore", ".gitignore", "" },
    { "README", "README", "" },
    { "archive.tar.gz", "archive", ".tar.gz" },
    { "foo.test.lua", "foo.test", ".lua" },
    { "中文.tex", "中文", ".tex" },
  }) do
    h.eq(
      { "/project/", { text = case[2], selected = true }, case[3] },
      path.rename_default("/project/" .. case[1], false)
    )
  end
  h.eq({ "/project/", { text = "dir.name", selected = true }, "" }, path.rename_default("/project/dir.name", true))
  local captured
  rename_input.open = function(opts, callback)
    captured = opts
    callback(nil)
  end
  local state = tree.state()
  select(state, h.root .. "/a.txt")
  key("r")
  h.eq("Rename: ", captured.prompt)
  h.eq("cursor", captured.position)
  h.eq("file", captured.completion)
  h.eq(h.root, captured.completion_cwd)
  h.eq({ "", { text = "a", selected = true }, ".txt" }, captured.default)
  h.eq(true, captured.hints)
  h.eq(nil, captured.on_change)
  h.eq(true, captured.validate("a.txt"))
  h.eq(true, captured.validate("new-name.txt"))
  h.eq(true, captured.validate(h.root .. "/new-name.txt"))
  assert(type(captured.validate("b.txt")) == "string")
  assert(type(captured.validate("")) == "string")
  assert(type(captured.validate("missing/child.txt")) == "string")
  assert(not vim.uv.fs_stat(h.root .. "/new-name.txt"), "preflight wrote a file")
  assert(vim.uv.fs_stat(h.root .. "/a.txt"))

  local tilde = h.write(h.root .. "/~name.txt")
  tree.refresh(state)
  select(state, tilde)
  key("r")
  h.eq({ "./", { text = "~name", selected = true }, ".txt" }, captured.default)
  h.eq(true, captured.validate("./~name.txt"))
  assert(vim.uv.fs_unlink(tilde))
  rename_input.open = nil
end)

h.test("filesystem watcher updates the tree", function()
  local state = tree.state()
  h.write(h.root .. "/watched.txt")
  assert(
    vim.wait(1500, function()
      for _, node in ipairs(state.nodes) do
        if node.name == "watched.txt" then
          return true
        end
      end
      return false
    end, 20),
    "watcher did not refresh"
  )
end)

h.test("opening files targets editor and follows current file", function()
  local state = tree.state()
  local origin = state.target_win
  select(state, h.root .. "/a.txt")
  key("<CR>")
  h.eq(origin, api.nvim_get_current_win())
  h.eq(h.root .. "/a.txt", api.nvim_buf_get_name(0))
  vim.cmd.edit(h.root .. "/src/child.lua")
  local selected = state.nodes[api.nvim_win_get_cursor(state.win)[1]]
  h.eq(h.root .. "/src/child.lua", selected.path)
end)

h.test("tab-local trees release their resources on native tab closure", function()
  local first = tree.state()
  vim.cmd.tabnew()
  local second = tree.open({ root = h.root .. "/src" })
  assert(first.buf ~= second.buf)
  select(second, h.root .. "/src/child.lua")
  key("<Tab>")
  local preview = assert(second.preview)
  vim.cmd.tabclose()
  assert(not api.nvim_buf_is_valid(second.buf))
  assert(not api.nvim_win_is_valid(preview.win) and not api.nvim_buf_is_valid(preview.buf))
  h.eq(nil, second.preview)
  h.eq({}, second.watchers)
  h.eq(first, tree.state())
  tree.close()
  assert(not api.nvim_buf_is_valid(first.buf))
  h.eq({}, first.watchers)
end)

h.test("entry limit bounds tree rendering", function()
  require("file_tools").setup({ tree = { max_entries = 3 } })
  local state = tree.open({ root = h.root })
  assert(#state.nodes <= 4)
  assert(state.nodes[#state.nodes].error)
  tree.close()
end)

h.test("tree skips protected editor targets", function()
  require("file_tools").setup({})
  local origin = api.nvim_get_current_win()
  vim.wo[origin].winfixbuf = true
  local state = tree.open({ root = h.root })
  select(state, h.root .. "/a.txt")
  key("<CR>")
  local target = api.nvim_get_current_win()
  assert(target ~= origin and target ~= state.win)
  h.eq(h.root .. "/a.txt", api.nvim_buf_get_name(0))
  h.eq(state.buf, api.nvim_win_get_buf(state.win))
  tree.close()
  vim.wo[origin].winfixbuf = false
  api.nvim_win_close(target, true)
end)

h.test("closing the only tree releases its native buffer lock", function()
  local state = tree.open({ root = h.root })
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if win ~= state.win then
      api.nvim_win_close(win, true)
    end
  end
  local win = state.win
  local cursor = api.nvim_win_get_cursor(win)
  key("f")
  h.eq({ win }, api.nvim_tabpage_list_wins(0))
  h.eq(win, api.nvim_get_current_win())
  h.eq(cursor, api.nvim_win_get_cursor(win))
  tree.close()
  assert(api.nvim_win_is_valid(win))
  h.eq(false, vim.wo[win].winfixbuf)
  h.eq("", vim.bo[api.nvim_win_get_buf(win)].buftype)
  assert(not api.nvim_buf_is_valid(state.buf))
  h.eq({}, state.watchers)
end)

h.test("opening from the only tree creates only the requested editor", function()
  for _, mapping in ipairs({ "<CR>", "S", "s", "t" }) do
    local state = tree.open({ root = h.root })
    api.nvim_win_close(state.target_win, true)
    select(state, h.root .. "/a.txt")
    key(mapping)
    h.eq(h.root .. "/a.txt", api.nvim_buf_get_name(0))
    h.eq(state.buf, api.nvim_win_get_buf(state.win))
    h.eq(true, vim.wo[state.win].winfixbuf)
    if mapping == "t" then
      h.eq(2, #api.nvim_list_tabpages())
      vim.cmd.tabclose()
    else
      h.eq(2, #api.nvim_tabpage_list_wins(0))
      api.nvim_win_close(api.nvim_get_current_win(), true)
    end
    tree.close()
  end
end)

h.test("go passes the selected file's literal path to the system opener", function()
  local files = require("file_tools")
  local opened = {}
  files.setup({
    opener = function(target)
      opened[#opened + 1] = target
      return true
    end,
  })
  local filename = h.write(h.root .. "/a file.pdf ")
  local editor = api.nvim_get_current_buf()
  local state = tree.open({ root = h.root })
  local binding = vim.fn.maparg("go", "n", false, true)
  h.eq(1, binding.buffer)

  select(state, h.root)
  key("go")
  select(state, h.root .. "/src")
  key("go")
  h.eq({}, opened)

  select(state, filename)
  key("go")
  h.eq({ filename }, opened)
  h.eq(state.win, api.nvim_get_current_win())
  h.eq(editor, api.nvim_win_get_buf(state.target_win))

  tree.close()
  files.setup()
end)

h.test("tree keymaps overlay defaults and dispatch actions with a scoped context", function()
  local files = require("file_tools")
  local handled, global, renamed = 0, 0, 0
  vim.keymap.set("n", "r", function()
    global = global + 1
  end)
  rename_input.open = function(_, callback)
    renamed = renamed + 1
    callback(nil)
  end
  files.setup({
    tree = {
      keymap = {
        bindings = {
          r = false,
          ["<F2>"] = "rename",
          z = {
            "preview",
            function(ctx)
              h.eq(h.root, ctx.root)
              h.eq(api.nvim_get_current_tabpage(), ctx.tab)
              h.eq(api.nvim_get_current_win(), ctx.win)
              h.eq(api.nvim_get_current_buf(), ctx.buf)
              h.eq(h.root .. "/src", ctx.node.path)
              ctx.node.path = "snapshot"
              handled = handled + 1
              return ctx.run("open")
            end,
            function()
              handled = handled + 10
            end,
            desc = "Preview a file or fold a directory",
          },
        },
      },
    },
  })
  local state = tree.open({ root = h.root })
  h.eq("[File tree] Close file tree", vim.fn.maparg("q", "n", false, true).desc)
  h.eq("[File tree] Move or rename file", vim.fn.maparg("<F2>", "n", false, true).desc)
  h.eq("[File tree] Preview a file or fold a directory", vim.fn.maparg("z", "n", false, true).desc)
  key("r")
  h.eq(1, global)
  select(state, h.root .. "/a.txt")
  key("<F2>")
  h.eq(1, renamed)
  select(state, h.root .. "/src")
  key("z")
  h.eq(1, handled)
  assert(state.expanded[h.root .. "/src"], "The action did not read the original node from the tree")

  local help
  local notify = vim.notify
  vim.notify = function(message)
    help = message
  end
  key("?")
  vim.notify = notify
  assert(help:find("\n<F2>  Move or rename file", 1, true))
  assert(help:find("\nz  Preview a file or fold a directory", 1, true))
  assert(not help:find("\nr  ", 1, true))

  tree.close()
  files.setup()
  vim.keymap.del("n", "r")
  rename_input.open = nil
end)

h.test("optional Git status shows badges and aggregates hidden descendants", function()
  local files = require("file_tools")
  local module = "git_tools.worktree_status"
  local preload, loaded = package.preload[module], package.loaded[module]
  local requests = {}
  package.loaded[module] = nil
  package.preload[module] = function()
    return {
      read = function(root, callback)
        requests[#requests + 1] = { root = root, respond = callback }
      end,
    }
  end
  local name = h.write(h.root .. "/中.txt")
  local dir = h.root .. "/src"
  local function wait_for_request(index, root)
    assert(vim.wait(1500, function()
      return requests[index] ~= nil
    end))
    h.eq(root, requests[index].root)
    return requests[index].respond
  end

  tree.open({ root = h.root })
  h.eq(nil, package.loaded[module])
  tree.close()

  files.setup({ tree = { git = true, git_badges = true } })
  local state = tree.open({ root = h.root })
  local respond = wait_for_request(1, h.root)
  select(state, name)
  local cursor = api.nvim_win_get_cursor(state.win)
  local namespace = api.nvim_get_namespaces()["file_tools.tree"]
  local function decorations(path)
    for row, node in ipairs(state.nodes) do
      if node.path == path then
        return api.nvim_buf_get_extmarks(state.buf, namespace, { row - 1, 0 }, { row - 1, -1 }, { details = true })
      end
    end
    error("missing node " .. path)
  end
  local function highlight(path, group)
    for _, extmark in ipairs(decorations(path)) do
      if extmark[4].hl_group == group then
        return true
      end
    end
  end

  local snapshot = {
    root = h.root,
    by_path = {
      [name] = { staged = "M", unstaged = "M" },
      [dir .. "/child.lua"] = { conflict = "UU" },
      [dir .. "/deleted.txt"] = { staged = "D" },
    },
  }
  respond(nil, snapshot)
  h.eq(cursor, api.nvim_win_get_cursor(state.win))
  assert(highlight(name, "FileToolsFile"))
  h.eq(nil, highlight(name, "FileToolsGitModified"))
  local marks = decorations(name)
  assert(vim.iter(marks):any(function(mark)
    local detail = mark[4]
    return detail.virt_text_pos == "inline" and vim.deep_equal(detail.virt_text, { { " MM", "FileToolsGitModified" } })
  end))
  h.eq(nil, state.expanded[dir])

  files.setup({ tree = { git = true, git_badges = "icons" } })
  tree.refresh(state, name)
  local function right_badge(path)
    for _, extmark in ipairs(decorations(path)) do
      if extmark[4].virt_text_pos == "right_align" then
        return extmark[4].virt_text
      end
    end
  end
  h.eq({ { "󰄬", "FileToolsGitStaged" }, { " " }, { "", "FileToolsGitModified" } }, right_badge(name))
  h.eq({ { "", "FileToolsGitConflict" } }, right_badge(dir))
  h.eq(nil, highlight(name, "FileToolsGitModified"))
  assert(highlight(dir, "FileToolsDirectory"))
  h.eq(nil, highlight(dir, "FileToolsGitConflict"))

  api.nvim_exec_autocmds("User", { pattern = "GitToolsWorktreeChanged", data = { root = h.root } })
  respond = wait_for_request(2, h.root)
  tree.open({ root = dir })
  respond(nil, { root = h.root, by_path = { [dir .. "/child.lua"] = { conflict = "UU" } } })
  h.eq(nil, right_badge(dir .. "/child.lua"))
  respond = wait_for_request(3, dir)
  respond(nil, { root = h.root, by_path = { [dir .. "/deleted.txt"] = { staged = "D" } } })
  h.eq("staged", state.git.marks[dir].kind)
  h.eq(nil, right_badge(dir .. "/child.lua"))

  tree.close()
  package.loaded[module] = nil
  package.preload[module] = function()
    error("optional Git provider unavailable")
  end
  state = tree.open({ root = h.root })
  assert(vim.wait(1500, function()
    return not state.git.pending
  end))
  h.eq(nil, state.git.marks)
  assert(highlight(name, "FileToolsFile"))

  tree.close()
  files.setup()
  package.preload[module], package.loaded[module] = preload, loaded
end)

h.test("tree renderer accepts distinct rows for the same path in a caller-owned window", function()
  local renderer = require("file_tools.tree_view")
  local direct = api.nvim_create_buf(false, true)
  local win = api.nvim_open_win(direct, false, { relative = "editor", row = 0, col = 0, width = 18, height = 2 })
  local name = "中" .. string.rep("長", 12) .. ".txt"
  local rows = {
    { id = 1, name = name, path = h.root .. "/" .. name, depth = 0 },
    { id = 2, name = name, path = h.root .. "/" .. name, depth = 0 },
  }
  vim.bo[direct].modifiable = false
  vim.wo[win].wrap = false
  renderer.render(win, rows, {
    git_badges = "icons",
    marks = { [1] = { kind = "added" }, [2] = { kind = "deleted" } },
    cursor = { 2 },
  })
  h.eq({ 2, rows[2].name_col }, api.nvim_win_get_cursor(win))
  h.eq(false, vim.bo[direct].modifiable)
  assert(not api.nvim_buf_get_lines(direct, 0, 1, false)[1]:find(".txt", 1, true))
  local namespace = api.nvim_get_namespaces()["file_tools.tree"]
  local groups = {}
  for _, mark in ipairs(api.nvim_buf_get_extmarks(direct, namespace, 0, -1, { details = true })) do
    if mark[4].virt_text_pos == "right_align" then
      groups[mark[2] + 1] = mark[4].virt_text[1][2]
    end
  end
  h.eq({ "FileToolsGitAdded", "FileToolsGitDeleted" }, groups)
  api.nvim_win_close(win, true)
  api.nvim_buf_delete(direct, { force = true })
end)

h.test("snapshot and restore preserve tree roots, expansion and selection", function()
  local state = tree.open({ root = h.root, focus = false })
  state.expanded[h.root .. "/src"] = true
  tree.refresh(state, h.root .. "/src/child.lua")
  local snapshot = tree.snapshot()
  h.eq(1, #snapshot)
  h.eq(h.root, snapshot[1].root)
  h.eq(true, snapshot[1].expanded[h.root .. "/src"])
  h.eq(h.root .. "/src/child.lua", snapshot[1].selected)
  tree.close_all()
  h.eq(nil, tree.state())
  tree.restore(snapshot)
  local restored = tree.state()
  assert(restored, "tree was not restored")
  h.eq(h.root, restored.root)
  h.eq(true, restored.expanded[h.root .. "/src"])
  tree.close_all()
end)

h.finish()
