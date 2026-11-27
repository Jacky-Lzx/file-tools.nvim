#!/usr/bin/env python3
"""Exercise the sudo authentication float with a fake sudo and real PTY input."""
import fcntl
import os
from pathlib import Path
import pty
import select
import struct
import subprocess
import tempfile
import termios
import time

ROOT = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix="file-tools-privileged-") as temp:
    folder = Path(temp)
    fake = folder / "sudo"
    fake.write_text("""#!/bin/sh
if [ "$1" = "-n" ]; then exit 1; fi
[ "$1" = "--" ] && shift
stty -echo
printf 'Test password: '
IFS= read -r password
stty echo
printf '\\n'
[ "$password" = "testpass" ] || exit 1
exec "$@"
""")
    fake.chmod(0o700)
    script = folder / "test.lua"
    script.write_text(r"""
vim.opt.rtp:prepend(vim.env.FILE_TOOLS_ROOT)
vim.o.swapfile = false
require('file_tools').setup()
local api = vim.api
local folder = vim.env.FILE_TOOLS_TEST_TMP
local stage = folder .. '/stage'
local results = {}
local cases = { 'success', 'stale', 'escape', 'close', 'wipe', 'failure', 'read' }
local index = 0
local function next_case()
  index = index + 1
  local case = cases[index]
  if not case then
    vim.fn.writefile(results, folder .. '/result')
    vim.cmd('qa!')
    return
  end
  vim.cmd('enew!')
  local win = api.nvim_get_current_win()
  local buf = api.nvim_get_current_buf()
  local auth_win, auth_buf
  local path = folder .. '/' .. case .. '.txt'
  api.nvim_buf_set_name(buf, path)
  api.nvim_buf_set_lines(buf, 0, -1, false, { 'snapshot' })
  local kind = case == 'read' and 'read' or 'write'
  if kind == 'read' then
    vim.fn.writefile({ 'read from disk' }, path)
    vim.bo[buf].modified = false
  end
  local state = require('file_tools.privileged')[kind](nil, {
    sudo = folder .. '/sudo',
    on_done = function(ok, err)
      vim.schedule(function()
        local checked, failure = xpcall(function()
          assert(auth_win and not api.nvim_win_is_valid(auth_win), 'authentication float remained open')
          assert(auth_buf and not api.nvim_buf_is_valid(auth_buf), 'authentication buffer remained loaded')
          assert(api.nvim_get_current_win() == win and api.nvim_get_current_buf() == buf)
          if case == 'success' then
            assert(ok, err)
            assert(not vim.bo[buf].modified)
            assert(vim.fn.readfile(path)[1] == 'snapshot')
          elseif case == 'read' then
            assert(ok, err)
            assert(api.nvim_buf_get_lines(buf, 0, -1, false)[1] == 'read from disk')
            assert(not vim.bo[buf].modified)
          else
            assert(not ok and vim.bo[buf].modified)
            assert(vim.fn.filereadable(path) == 0, 'failed operation wrote to disk')
            if case == 'stale' then
              assert(err:find('Buffer changed', 1, true), err)
            elseif case == 'escape' or case == 'close' or case == 'wipe' then
              assert(err == 'cancelled', err)
            end
          end
        end, debug.traceback)
        if not checked then
          vim.fn.writefile({ failure }, folder .. '/result')
          vim.cmd('cquit')
          return
        end
        results[#results + 1] = 'ok ' .. case
        vim.defer_fn(next_case, 60)
      end)
    end,
  })
  vim.defer_fn(function()
    assert(vim.wait(2000, function()
      local view = state.auth_view
      return view and api.nvim_buf_get_lines(view.buf, 0, 1, false)[1]:find('Test password: ', 1, true)
    end), 'authentication prompt did not appear')
    auth_win, auth_buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
    local frame = api.nvim_win_get_config(auth_win)
    assert(frame.relative == 'editor', 'authentication did not open a float')
    assert(frame.height == 1, 'authentication input must occupy one row')
    assert(frame.title and frame.title[2][1] == ' sudo authentication ')
    assert(frame.footer and frame.footer[#frame.footer][1] == ' Esc cancel ')
    assert(frame.row == 3 and frame.col == 9 and frame.width == 80, 'unexpected authentication float geometry')
    assert(frame.border[1] == '╭', 'authentication must use a rounded border')
    assert(vim.bo[auth_buf].buftype == 'terminal' and vim.fn.mode() == 't')
    if case == 'stale' then
      api.nvim_buf_set_lines(buf, 0, -1, false, { 'newer edits' })
    end
    vim.fn.writefile({ case }, stage)
  end, 100)
end
vim.defer_fn(next_case, 50)
""")
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 100, 0, 0))
    env = dict(os.environ, TERM="xterm-256color", FILE_TOOLS_ROOT=str(ROOT),
               FILE_TOOLS_TEST_TMP=temp, NVIM_LOG_FILE=str(folder / "nvim.log"),
               XDG_STATE_HOME=str(folder / "state"))
    proc = subprocess.Popen(["nvim", "-u", "NONE", "-i", "NONE", "-n", "-c", f"luafile {script}"],
                            stdin=slave, stdout=slave, stderr=slave, env=env, cwd=ROOT)
    os.close(slave)
    sent, output = set(), bytearray()
    deadline = time.monotonic() + 20
    try:
        while proc.poll() is None and time.monotonic() < deadline:
            ready, _, _ = select.select([master], [], [], 0.05)
            if ready:
                try:
                    output.extend(os.read(master, 65536))
                except OSError:
                    break
            stage_file = folder / "stage"
            case = stage_file.read_text().strip() if stage_file.exists() else ""
            if case and case not in sent:
                if case == "escape":
                    os.write(master, b"\x1b")
                elif case == "close":
                    os.write(master, b"\x1c\x0e:close\r")
                elif case == "wipe":
                    os.write(master, b"\x1c\x0e:bd!\r")
                else:
                    os.write(master, b"wrong\r" if case == "failure" else b"testpass\r")
                sent.add(case)
        proc.wait(timeout=3)
        result = (folder / "result").read_text() if (folder / "result").exists() else output.decode(errors="replace")[-3000:]
        assert proc.returncode == 0 and len(result.splitlines()) == 7, result
        assert b"Test password:" in output and b"testpass" not in output, "Password input was echoed"
        print(result, end="")
        print("Real PTY: floating authentication, hidden password input, cancellation and I/O passed")
    finally:
        if proc.poll() is None:
            proc.kill()
        proc.wait()
        os.close(master)
