# Workflow and integration guide

[Quick start](../README.md) · [Complete reference](file-tools.txt)

Configuration defaults and API contracts are maintained in the help reference.
The examples here illustrate particular workflows.

## Installation details

With lazy.nvim:

```lua
{
  "Jacky-Lzx/file-tools.nvim",
  name = "file-tools.nvim",
  main = "file_tools",
  cmd = { "FileTools" },
  dependencies = {
    "Jacky-Lzx/base-tools.nvim",
    { "Jacky-Lzx/theme-tools.nvim", name = "theme-tools.nvim" },
    "nvim-tree/nvim-web-devicons",
  },
  opts = {},
  keys = {
    { "<leader>e", "<Cmd>FileTools toggle<CR>", desc = "File tree" },
  },
}
```

`:FileTools` toggles the tree while keeping focus and cursor position in the
current window. With `tree.follow` enabled (the default), opening also expands
and selects the current file, using its parent as root if outside the tree root.
`open [directory]` and `find` focus the tree; `close` and `refresh`
manage it. Use `<C-w>h` to enter a tree on the left.
`:FileTools create path` creates a file (trailing `/` creates a directory), and
`:FileTools rename destination` moves the current file. Arguments are literal
paths with spaces supported; no shell quotes are needed.

## Tree

| Keys | Action |
| --- | --- |
| Enter, `l`, double-click | Open a file or fold a directory |
| `go` | Open the selected file with the system application |
| `h` | Collapse or select parent |
| Tab | Open a single floating preview |
| `P`, Esc | Toggle following preview, close preview |
| `s`, `S`, `t` | Vertical split, horizontal split, tab |
| `a`, `r`, `d` | Create, move/rename, confirmed permanent delete |
| `y`, `x`, `p` | Copy, cut, paste |
| `gy` | Copy path relative to the tree root to unnamed and clipboard registers |
| `gY` | Copy absolute path to unnamed and clipboard registers |
| `.`, `R` | Toggle dotfiles, refresh |
| `-`, `C` | Use parent or selected directory as root |
| `f` | Reveal editor file |
| `q`, `?`, `/` | Close, help, native filename search |

Only expanded directories are scanned. Visible directories are watched (up to
64 per tree), with manual refresh available. Large trees stop at an entry limit.
Directory symlinks are displayed without recursive traversal. Files open in the
editing window, and following the current file does not steal focus.

The tree protects its window with Neovim's native `winfixbuf`. Opening a file
prefers an unlocked editor in the same tab, then an unlocked `nofile` start
screen, then creates an editor to the right. Protected, floating/preview,
terminal and quickfix windows are skipped. Explicit splits create an editor
without cloning a start screen. Closing the last tree releases its buffer lock.

When ui-tools manages window bars, the tree declares a centered `Files` title
and a minimal `file-tools` footer through buffer-local bar profiles.

Tab opens a single floating preview beside Files without moving focus. Pressing
Tab again keeps it open until the selection moves. `P` enables following on a
file, and Tab switches to single preview. Selecting a directory or the root row
hides the float. Following resumes automatically on the next file. Press `P`
or Esc to stop following even while the float is hidden. Leaving Files or
closing the tree also stops the preview and releases its resources.
The float adapts to terminal resizing. Text previews read at most 256 KiB,
show up to 500 lines and limit each line to 2000 bytes. Other binary files show
a placeholder.
Text highlighting uses the installed Tree-sitter parser and runtime highlight
queries, with Vim syntax as a fallback. The preview sets its filetype without
running FileType handlers or attaching language servers; LSP semantic tokens
and editor-specific decorations are not copied from editing buffers.

Images and the first page of PDFs render through the optional `image-tools.nvim`
embedded API, loaded only for media previews. Add it to your plugin manager
(lazy loading is supported). Rendering requires a Kitty graphics compatible
terminal and `termguicolors`; conversion uses image-tools' configured tools
(ImageMagick, with Ghostscript for PDF). Missing dependencies and rendering
errors appear inside the preview. Source files and editor buffers stay untouched.
PDF previews rasterize vectors to the float's pixel size with 2× sampling,
using measured terminal cell pixels or image-tools' `cell_size` fallback. Small
cropped PDFs therefore gain detail before display instead of being enlarged
from a fixed-DPI image. Targets use 64-pixel buckets and obey image-tools' pixel
and dimension limits. Shrinking reuses pixels; growing upgrades them as needed.
Adaptive PDF previews also require `pdfinfo` (Poppler) for page dimensions.

File and folder icons are enabled by default and require a Nerd Font in your
terminal. When available, `nvim-web-devicons` supplies filename/extension icons
and their colors; otherwise files use a generic icon. Folder icons reflect their
open/closed state. Set `tree.icons = false` to hide icons and skip the provider.

### Git status

Install `git-tools.nvim` with worktree status support and make it available on
Neovim's runtimepath. Then enable `tree.git` in File-tools:

```lua
require("file_tools").setup({ tree = { git = true, git_badges = "icons" } })
```

`git_badges = "icons"` places status icons at the right edge. A file with
staged and unstaged changes shows both icons. A directory shows the icon for
its highest-priority change, including changes below collapsed directories and
deleted files. Conflicts take priority, followed by unstaged, staged, and
untracked changes. The icons follow the shared theme icon settings when available.

Use `git_badges = true` for text after the filename. For example, `M.` is
staged, `.M` is unstaged, `MM` is both, `??` is untracked, and `UU` is a
conflict. Git colors apply to badges only. Set `git_badges = false` to hide
the badges.

The tree shows disk and index status for the repository containing its root.
Press `R` to refresh after running Git commands elsewhere. The tree works
normally without the provider or outside a repository.

## Open with a system application

```lua
local files = require("file_tools")
local ok, err = files.open_external("assets/diagram.pdf")
files.open_external("https://neovim.io")
vim.keymap.set({ "n", "x" }, "go", files.open_at_cursor)
```

These APIs use the system application, while `files.open()` opens the file tree.
Relative paths are tried beside the current buffer, then in the working directory,
then at the nearest Git root. Missing paths are passed relative to the working
directory so the system opener can report the error. Absolute paths and URI schemes
are passed through; a leading `~/` expands to the home directory. Other characters
remain literal. `open_at_cursor()` uses `<cfile>` in Normal mode or the active
characterwise, linewise or blockwise Visual selection (including exclusive selection),
leaves Visual mode and opens synchronously.

The default backend is `vim.ui.open`. Set `setup({ opener = function(target) ... end })`
to use a custom backend. It must return a truthy result on launch success, or
`nil/false, error` on failure. Both APIs return `true` or `nil, error`;
`open_at_cursor()` also notifies on failure. No global mappings are installed.
LSP integrations can call `files.open_at_cursor` from their fallback callback;
file-tools itself does not query document links or depend on an LSP plugin.

## Privileged files

`:FileTools sudo_read [path]` reads a file with sudo into the current buffer.
Use `:FileTools sudo_read! [path]` to discard unsaved changes.
`:FileTools sudo_write [path]` writes a snapshot with sudo. Both subcommands
use the current file when the path is omitted. An alternate write destination
keeps the original buffer name and dirty state. Normal `:write` and tree
operations never escalate automatically.

If an interactive `:write` fails to save the current file because of filesystem
permissions, file-tools suggests `:FileTools sudo_write` alongside the original
Neovim error.

When sudo needs authentication, a focused, single-line terminal float opens
near the top of the editor. Enter your password directly at the sudo prompt.
Press Esc or close the float to cancel.
Authentication and transfer share one sudo process so PTY-scoped and
process-scoped credential caches work. Sudo handles password input without echo.
Without an attached UI, an uncached credential fails with an explanatory message.

```lua
local files = require("file_tools")
local operation = files.privileged_write(nil, {
  on_done = function(ok, err) end, -- optional; defaults to a notification
})
-- operation.cancel()
-- files.privileged_read('/etc/hosts', { force = true })
```

Native Neovim serialization preserves file encoding, BOM, line endings and final
newline options. Private staging files are removed on completion/cancellation.
Changed, renamed or deleted buffers are guarded across asynchronous work;
newer edits are never marked as saved. Writes overwrite the destination in place
using sudo and dd; they are not atomic and do not create backups. A changed
snapshot detected before transfer is refused. A disk failure can leave a partial
write. The `sudo` executable and `timeout_ms` can be overridden per API call.

## Shared themes

When `theme-tools.nvim` is loaded, the tree subscribes to its shared semantic
palette using `on_change("file-tools.tree", ...)`. File and directory colors,
symlinks, root title, sidebar background, cursor line, separator and error/warning
rows follow theme switches, transparency and palette overrides. Open trees keep
their buffers, selection and folds while colors update. Later loading through
`ThemeToolsReady` is supported, and repeated setup keeps the subscription.

The dependency declaration above loads the theme service before the tree. If
`theme-tools` is already configured separately, keep that configuration. File-tools
never initializes the theme manager or selects a colorscheme itself. Without the
service, its highlight groups link to standard Neovim groups.

Public highlight definitions from your colorscheme or user overrides take precedence
over shared palette updates. Private default targets are refreshed on theme changes.
