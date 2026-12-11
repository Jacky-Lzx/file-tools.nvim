# file-tools.nvim

File operations, a tab-local tree and reusable path workflows.

## Features

- Browse a tree with configurable local mappings and keep the working directory.
- Show Git status icons in the tree with optional [git-tools.nvim](https://github.com/Jacky-Lzx/git-tools.nvim), `tree.git = true`, and `tree.git_badges = "icons"`.
- Create, rename, move and delete files with LSP file-operation integration.
- Open paths, preview files and reconcile external filesystem changes.

## Requirements

Neovim **0.13.0+** and [base-tools.nvim](https://github.com/Jacky-Lzx/base-tools.nvim) **0.1.x** (at least **0.1.17**).
Theme, file icons and image previews have optional providers.

## Installation

With lazy.nvim:

```lua
{
  "Jacky-Lzx/file-tools.nvim",
  main = "file_tools",
  dependencies = { "Jacky-Lzx/base-tools.nvim" },
  opts = {},
}
```

Or put this repository and base-tools.nvim on `runtimepath`, then call:

```lua
require("file_tools").setup({})
```

## Usage

```vim
:FileTools toggle
```

## Documentation

- [Complete reference](doc/file-tools.txt) — `:help file-tools`.
- [Workflow and integration guide](doc/guide.md).
- Diagnose availability with `:checkhealth file_tools`.

## Development

Run from the repository root:

```sh
python3 tests/run.py unit --filter docs
python3 tests/run.py default
```

See [the test workflow](tests/README.md) for dependencies, optional suites and
retained failure evidence. Local development overrides belong in your package
manager configuration; public installation uses the repository above.

[License](LICENSE).
