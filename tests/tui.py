"""Drive the native file tree through PTY input, with rendered-cell checks."""
import base64
import fcntl
import json
import os
from pathlib import Path
import pty
import re
import select
import signal
import shutil
import struct
import subprocess
import sys
import tempfile
import termios
import time

root = Path(__file__).resolve().parents[1]
configured = os.environ.get("FILE_TOOLS_CONFIGURED") == "1"
theme_test = os.environ.get("FILE_TOOLS_THEME_TEST") == "1"
integrated = os.environ.get("FILE_TOOLS_INTEGRATED") == "1"
image_test = os.environ.get("FILE_TOOLS_IMAGE_TEST") == "1"
highlight_test = os.environ.get("FILE_TOOLS_HIGHLIGHT_TEST") == "1"
image_root = Path(os.environ.get("FILE_TOOLS_IMAGE_TOOLS", root.parent / "image-tools.nvim"))
dashboard_test = os.environ.get("FILE_TOOLS_DASHBOARD_TEST")
assert not integrated or configured, "Integrated acceptance requires FILE_TOOLS_CONFIGURED=1"
assert not dashboard_test or integrated, "Dashboard acceptance requires the actual configured integrations"
assert not highlight_test or integrated, "TeX highlighting acceptance requires the actual configured integrations"
def input_path(name, required=False):
    value = os.environ.get(name)
    if not value:
        if required:
            raise ValueError(name + " is required")
        return None
    path = Path(value).expanduser().resolve()
    if not path.is_file():
        raise ValueError(name + " must name an existing file: " + str(path))
    return str(path)


config_init = input_path("FILE_TOOLS_CONFIG_INIT", required=True) if configured else None
config_setup = input_path("FILE_TOOLS_CONFIG_SETUP") if configured else None
adapter = input_path("FILE_TOOLS_TEST_ADAPTER", required=True) if integrated else None

with tempfile.TemporaryDirectory(prefix="file-tools-tui-") as temporary:
    fixture = Path(temporary).resolve() / "project-当前目录"
    snapshot_file = fixture.parent / "snapshot.json"
    fixture.mkdir()
    (fixture / "src").mkdir()
    (fixture / "src/child.txt").write_text("child\n")
    (fixture / "current.txt").write_text("current\n")
    (fixture / "current.lua").write_text("return {}\n")
    long_name_prefix = "前缀_file"
    long_name = long_name_prefix + "_name_with_a_long_tail_末"
    (fixture / long_name).write_text("long name\n")
    if highlight_test:
        (fixture / "style.tex").write_text("\\usepackage{geometry}\n% preview comment\n\\geometry{left=0.75in}\n$x + \\alpha$\n")
    (fixture / ".hidden").write_text("hidden\n")
    if image_test:
        shutil.copyfile(image_root / "tests/fixtures/fixture.png", fixture / "preview image.PNG")
        pdf_fixture = Path(os.environ.get("FILE_TOOLS_PDF_FIXTURE", image_root / "tests/fixtures/fixture.pdf"))
        shutil.copyfile(pdf_fixture, fixture / "preview pages.pdf")
        metadata = subprocess.run(["pdfinfo", "-f", "1", "-l", "1", str(pdf_fixture)],
                                  capture_output=True, text=True, check=True, env=dict(os.environ, LC_ALL="C")).stdout
        page_size = re.search(r"(?:Page +1 +size|Page size):\s+([\d.]+) x ([\d.]+) pts", metadata)
        assert page_size, metadata
        page_width, page_height = map(float, page_size.groups())
        rotation = re.search(r"(?:Page +1 +rot|Page rot):\s+(-?\d+)", metadata)
        if rotation and int(rotation[1]) % 180:
            page_width, page_height = page_height, page_width
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 140, 0, 0))
    env = dict(os.environ, TERM="xterm-256color", FILE_TOOLS_ROOT=str(root),
               FILE_TOOLS_FIXTURE=str(fixture), XDG_STATE_HOME=str(fixture / "state"),
               XDG_CACHE_HOME=str(fixture / "cache"), NVIM_LOG_FILE=str(fixture / "nvim.log"))
    if image_test:
        env.update(TERM="xterm-kitty", KITTY_WINDOW_ID="file-tools-pty-test")
        for name in ("TMUX", "ZELLIJ", "SSH_CONNECTION", "SSH_TTY"):
            env.pop(name, None)
    init = config_init or "NONE"
    setup = []
    if config_setup:
        env["FILE_TOOLS_CONFIG_SETUP"] = config_setup
        setup = ["--cmd", "lua dofile(vim.env.FILE_TOOLS_CONFIG_SETUP)"]
    if adapter:
        env["FILE_TOOLS_TEST_ADAPTER"] = adapter
    child = subprocess.Popen([env.get("NVIM_BIN", "nvim"), "--cmd", "let g:loaded_wakatime=1", *setup, "-u", init,
                              "-i", "NONE", "-n", "-c", "luafile " + str(root / "tests/tui.lua")],
                             stdin=slave, stdout=slave, stderr=slave, env=env, cwd=fixture)
    transcript = bytearray()
    pattern = re.compile(rb"\x1b_G([^;\x1b]+)(?:;([^\x1b]*))?\x1b\\")
    offset, pending, uploads, placements = 0, None, [], []
    active_placements = set()

    def respond():
        global offset, pending
        for match in pattern.finditer(transcript, offset):
            offset = match.end()
            fields = dict(part.split(b"=", 1) for part in match[1].split(b","))
            action, identifier = fields.get(b"a"), fields.get(b"i")
            data = None
            if action == b"t":
                if fields.get(b"t") == b"f":
                    data = Path(base64.b64decode(match[2]).decode()).read_bytes()
                else:
                    pending = [fields, [match[2]]]
            elif pending is not None and b"m" in fields:
                pending[1].append(match[2])
            if pending is not None and fields.get(b"m") == b"0":
                fields, chunks = pending
                identifier = fields[b"i"]
                data, pending = base64.b64decode(b"".join(chunks)), None
            if data is not None:
                assert data.startswith(b"\x89PNG\r\n\x1a\n"), "Preview did not upload PNG data"
                uploads.append(data)
            if action == b"p":
                placements.append(fields)
                active_placements.add((identifier, fields.get(b"p")))
            elif action == b"d":
                assert fields.get(b"d") not in (b"A", b"a"), "Preview deleted unrelated terminal images"
                active_placements.difference_update({item for item in active_placements
                    if item[0] == identifier and (b"p" not in fields or item[1] == fields[b"p"])})
            if (data is not None or action == b"p") and fields.get(b"q") != b"2":
                placement = b",p=" + fields[b"p"] if action == b"p" and b"p" in fields else b""
                os.write(master, b"\x1b_Gi=" + identifier + placement + b";OK\x1b\\")

    def drain(duration=0.1):
        deadline = time.monotonic() + duration
        while time.monotonic() < deadline:
            if select.select([master], [], [], min(0.02, max(0, deadline - time.monotonic())))[0]:
                try:
                    transcript.extend(os.read(master, 65536))
                    if image_test:
                        respond()
                except OSError:
                    break

    def send(text):
        os.write(master, text.encode())
        drain()

    def snapshot(predicate, label, timeout=5):
        deadline = time.monotonic() + timeout
        value = None
        while time.monotonic() < deadline:
            snapshot_file.unlink(missing_ok=True)
            send("\x1b[24~")
            if snapshot_file.exists():
                value = json.loads(snapshot_file.read_text())
                if predicate(value):
                    if value.get("tree"):
                        assert value["tree"]["textoff"] == 0, "Tree inherited an empty gutter: " + json.dumps(value["tree"])
                        assert value["tree"]["statuscolumn"] == "", "Tree kept a custom status column"
                        assert value["tree"]["winfixbuf"], "Files window lost native buffer protection"
                        if integrated:
                            top, bottom = value["tree_bars"]["top"], value["tree_bars"]["bottom"]
                            assert top.strip() == "Files", "Missing tree title: " + top
                            assert abs(len(top) - len(top.lstrip()) - (len(top) - len(top.rstrip()))) <= 1, top
                            if not value.get("dashboard"):
                                assert bottom.strip() == "file-tools", "Unexpected tree footer: " + bottom
                    return value
        raise AssertionError(label + "\n" + json.dumps(value, ensure_ascii=False) + "\n" + transcript.decode(errors="replace")[-2500:])

    try:
        for _ in range(100):
            drain(0.1)
            if (fixture / "ready").exists():
                break
        assert (fixture / "ready").exists(), transcript.decode(errors="replace")[-3000:]
        actions = json.loads((fixture / "ready").read_text())
        if dashboard_test:
            startup = snapshot(lambda v: bool(v.get("dashboard")), "Startup dashboard did not open")
            assert len(startup["windows"]) == 1
            send(actions["toggle"])
            opened = snapshot(lambda v: bool(v.get("tree")), "Files did not open alongside dashboard")
            assert opened["origin"] and not opened["tree"]["focus"], "Toggle stole dashboard focus"
            # The dashboard recenters its content on WinResized; keep its selected action.
            assert opened["dashboard"]["selected"] == startup["dashboard"]["selected"], "Toggle changed dashboard selection"
            assert len(opened["windows"]) == 2 and opened.get("dashboard")
            send("\x17h")  # Enter Files explicitly for picker/tree interaction
            if dashboard_test == "picker":
                send(actions["files"])
                snapshot(lambda v: v.get("picker", {}).get("ready"), "File picker did not open")
                send("\x1b")
                cancelled = snapshot(lambda v: not v.get("picker") and v.get("tree", {}).get("focus"), "Cancellation lost Files focus")
                assert len(cancelled["windows"]) == 2 and cancelled["dashboard"] == startup["dashboard"]
                send(actions["files"])
                snapshot(lambda v: v.get("picker", {}).get("ready"), "File picker did not reopen")
                send("current.lua")
                snapshot(lambda v: v.get("picker", {}).get("query") == "current.lua" and v["picker"]["ready"], "File query did not settle")
                send("\r")
            else:
                send("/current.lua\r\r")
            chosen = snapshot(lambda v: v["origin"] and v["current"] == str(fixture / "current.lua") and not v.get("dashboard"), "Selected file did not replace the dashboard")
            assert len(chosen["windows"]) == 2, "Opening created an extra editor split"
            assert chosen["laststatus"] == 2, "Dashboard did not restore the statusline"
            assert chosen["tree"]["buf"] == opened["tree"]["buf"]
            assert all(b["name"] for b in chosen["listed"]), "Opening left unnamed placeholder buffers"
            assert startup["dashboard"]["buf"] not in [b["id"] for b in chosen["buffers"]]
            assert startup["dashboard"]["source"] not in [b["id"] for b in chosen["buffers"]]
            print("PTY (configured dashboard): Files + " + dashboard_test + " reuses dashboard window, restores bars and removes startup placeholders")
            sys.exit(0)
        send("0lll")
        before = snapshot(lambda v: v["origin"], "Editor did not receive cursor movement")
        toggle = actions["toggle"] if integrated else "\x1b[17~"  # Declared toggle or isolated F6
        send(toggle)
        opened = snapshot(lambda v: bool(v.get("tree")), "Tree did not open")
        assert opened["origin"] and not opened["tree"]["focus"], "Toggle stole editor focus"
        assert opened["origin_cursor"] == before["origin_cursor"], "Toggle moved editor cursor"
        assert opened["tree"]["selected"] == before["current"], "Toggle did not reveal current file"
        send(toggle)
        closed = snapshot(lambda v: not v.get("tree"), "Toggle did not close tree from editor")
        assert closed["origin"] and closed["origin_cursor"] == before["origin_cursor"]
        send(toggle)
        reopened = snapshot(lambda v: bool(v.get("tree")), "Toggle did not reopen tree")
        assert reopened["origin"] and not reopened["tree"]["focus"], "Reopening stole editor focus"
        assert reopened["origin_cursor"] == before["origin_cursor"], "Reopening moved editor cursor"
        assert reopened["tree"]["selected"] == before["current"], "Reopening did not reveal current file"
        send("\x17h")  # Enter Files explicitly for tree interaction
        opened = snapshot(lambda v: v.get("tree", {}).get("focus"), "Could not enter Files")
        assert opened["tree"]["lines"][0].endswith(fixture.name)
        root_label = "…" + fixture.name  # 17 display cells, including the wide characters.
        send(":vertical resize 17\r")
        narrow = snapshot(lambda v: v["tree"]["width"] == 17 and v["tree"]["lines"][0] == root_label,
                          "Tree root did not clip from the left after narrowing")
        assert root_label in narrow["screen"], "Clipped root did not reach rendered cells"
        assert narrow["tree"]["root"] == str(fixture) and narrow["tree"]["cursor"] == opened["tree"]["cursor"]
        clipped_file = next(line for line in narrow["tree"]["lines"] if long_name_prefix in line)
        assert clipped_file.endswith("…") and clipped_file in narrow["screen"], narrow["screen"]
        send(":set wrap\r")
        wrapped = snapshot(lambda v: v["tree"]["lines"][0] == str(fixture)
                           and any(line.endswith(long_name) for line in v["tree"]["lines"]),
                           "Wrap did not restore the full root and filename")
        assert clipped_file.removesuffix("…") in wrapped["screen"], "Filename wrapped before using the first row"
        assert "末" in wrapped["screen"], "Wrapped filename tail did not reach rendered cells"
        assert wrapped["tree"]["selected"] == opened["tree"]["selected"]
        send(":lua vim.opt_local.wrap = false\r")
        snapshot(lambda v: v["tree"]["lines"][0] == root_label and clipped_file in v["tree"]["lines"],
                 "Disabling wrap did not restore clipping")
        send(f':vertical resize {opened["tree"]["width"]}\r')
        wide_file = next(line for line in opened["tree"]["lines"] if long_name_prefix in line)
        snapshot(lambda v: v["tree"]["lines"][0] == opened["tree"]["lines"][0] and wide_file in v["tree"]["lines"],
                 "Tree root and filename did not expand after widening")
        assert opened["directory_text"] in opened["tree"]["lines"]
        assert opened["directory_text"] in opened["screen"] and "current.txt" in opened["screen"]
        icon = opened["file_icon"]
        assert icon["text"] == icon["expected"] == icon["cell"], "File icon did not reach rendered cells"
        if integrated:
            assert icon["provider"], "Configured icon provider did not load on first tree use"
            assert icon["icon_attr"] != icon["name_attr"], "File icon lost its own color"
        assert ".hidden" not in "\n".join(opened["tree"]["lines"])
        assert opened["tree"]["watchers"] > 0
        if theme_test:
            frames = []
            for expected in ("theme-tools-mocha", "theme-tools-dracula", "theme-tools-mocha"):
                send("\x1b[18~")  # F7 switches real theme-tools themes
                frame = snapshot(lambda v: v.get("palette", {}).get("name") == expected,
                                 "Shared theme did not reach the tree")
                palette, colors = frame["palette"], frame["colors"]
                assert colors["Root"]["fg"] == int(palette["ui"]["accent"][1:], 16)
                assert colors["Directory"]["fg"] == int(palette["palette"]["blue"][1:], 16)
                assert colors["WinSeparator"]["fg"] == int(palette["ui"]["border"][1:], 16)
                assert frame["tree"]["cursor"] == opened["tree"]["cursor"]
                assert frame["tree"]["buf"] == opened["tree"]["buf"]
                assert frame["directory_text"] in frame["screen"]
                assert frame["file_icon"]["cell"] == frame["file_icon"]["expected"]
                if integrated:
                    assert frame["file_icon"]["icon_attr"] != frame["file_icon"]["name_attr"]
                frames.append(frame)
            assert frames[0]["directory_attr"] != frames[1]["directory_attr"], "Visible directory cells did not change color"
            assert frames[-1]["palette"]["ui"]["bg"] == "NONE"
            assert frames[-1]["colors"]["Normal"].get("bg") is None
            for mode, expected_icon in (("ascii", "f"), ("none", ""), ("devicons", "")):
                send("\x1b[19~")  # F8 changes the shared icon policy while Files stays open.
                frame = snapshot(lambda v: v.get("file_icon", {}).get("expected") == expected_icon
                                 and v["file_icon"]["text"] == expected_icon,
                                 "Shared icon mode did not reach the tree: " + mode)
                assert frame["directory_text"] in frame["screen"]
                assert frame["file_icon"]["cell"] == expected_icon
                assert frame["tree"]["selected"] == opened["tree"]["selected"]
        if integrated:
            send(actions["files"])
            snapshot(lambda v: v.get("picker", {}).get("ready"), "Configured file picker did not open from Files")
            send("\x1b")
            snapshot(lambda v: not v.get("picker") and v.get("tree", {}).get("focus"), "Picker cancellation did not return to Files")
            send(actions["files"])
            snapshot(lambda v: v.get("picker", {}).get("ready"), "Configured file picker did not reopen")
            send("current.lua")
            snapshot(lambda v: v.get("picker", {}).get("query") == "current.lua" and v["picker"]["ready"], "File query did not settle")
            send("\r")
            chosen = snapshot(lambda v: not v.get("picker") and v["origin"] and v["current"] == str(fixture / "current.lua"), "File picker replaced Files instead of the editor")
            assert chosen["tree"]["buf"] == opened["tree"]["buf"], "File picker destroyed the Files buffer"
            send("\x17h")
        send("/src\r\tP")
        snapshot(lambda v: not v.get("preview") and v["tree"]["focus"],
                 "Tab or P opened a directory preview")
        send("/current.txt\r\t")
        previewed = snapshot(lambda v: v.get("preview", {}).get("lines", [None])[0] == "current",
                             "Tab did not show text preview")
        assert previewed["tree"]["focus"] and "current" in previewed["screen"]
        assert not previewed["preview"]["config"]["focusable"]
        send("\t")
        repeated = snapshot(lambda v: bool(v.get("preview")), "Repeated Tab closed the single preview")
        assert repeated["preview"]["win"] == previewed["preview"]["win"]
        send("/current.lua\r")
        snapshot(lambda v: not v.get("preview") and v["tree"]["focus"],
                 "Single preview followed the new selection")
        send("P")
        snapshot(lambda v: v.get("preview", {}).get("lines", [None])[0] == "return {}",
                 "P did not enable following preview")
        send("/current.txt\r")
        snapshot(lambda v: v.get("preview", {}).get("lines", [None])[0] == "current",
                 "Following preview did not update selection")
        send("/src\r")
        snapshot(lambda v: not v.get("preview") and v["tree"]["focus"],
                 "Selecting a directory left the following preview open")
        send("/current.txt\r")
        snapshot(lambda v: v.get("preview", {}).get("lines", [None])[0] == "current",
                 "Following preview did not resume after selecting a directory")
        send("P")
        snapshot(lambda v: not v.get("preview") and v["tree"]["focus"], "P did not hide preview")
        send("\t\x1b")
        snapshot(lambda v: not v.get("preview") and v["tree"]["focus"], "Escape did not close preview")
        if image_test:
            media_win = None
            image_size = None
            for name in ("preview image", "preview pages"):
                send("/" + name + "\r" + ("P" if media_win is None else ""))
                frame = snapshot(lambda v: v.get("preview", {}).get("stage") == "ready"
                                 and v["preview"]["grid"], "Image/PDF did not render: " + name, timeout=15)
                assert frame["tree"]["focus"] and frame["preview"]["path"].startswith(str(fixture))
                assert "Preview:" not in "\n".join(frame["preview"]["lines"])
                if media_win is None:
                    media_win = frame["preview"]["win"]
                    image_size = frame["preview"]["placement_size"]
                    assert struct.unpack(">II", uploads[-1][16:24]) == (160, 100), "Native PNG pixels changed"
                assert frame["preview"]["win"] == media_win, "Navigation replaced the preview window"
                if name == "preview pages":
                    target = frame["preview"]["raster_size"]
                    pixel_width, pixel_height = struct.unpack(">II", uploads[-1][16:24])
                    scale = min(target["width"] / page_width, target["height"] / page_height)
                    assert abs(pixel_width - page_width * scale) <= 2 and abs(pixel_height - page_height * scale) <= 2, (
                        "PDF raster does not fill its viewport pixel target", pixel_width, pixel_height, target)
                    if not os.environ.get("FILE_TOOLS_PDF_FIXTURE"):
                        assert frame["preview"]["placement_size"] == image_size, "PDF detail enlarged the displayed preview"
                    before = len(uploads)
                    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 100, 1000, 600))
                    os.kill(child.pid, signal.SIGWINCH)
                    resized = snapshot(lambda v: v.get("preview", {}).get("stage") == "ready"
                                       and v["preview"]["config"]["width"] < frame["preview"]["config"]["width"],
                                       "PDF preview did not adapt to resize")
                    assert len(uploads) == before, "Resize uploaded duplicate pixels"
                    assert resized["tree"]["focus"]
                    assert resized["preview"]["raster_size"] == target, "Shrinking discarded reusable PDF detail"
                    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 60, 180, 1800, 1200))
                    os.kill(child.pid, signal.SIGWINCH)
                    larger = snapshot(lambda v: v.get("preview", {}).get("stage") == "ready"
                                      and v["preview"].get("raster_size", {}).get("width", 0) > target["width"],
                                      "Growing the PDF preview did not upgrade raster detail")
                    assert len(uploads) == before + 1, "Growing PDF did not upload upgraded pixels"
                    assert larger["tree"]["focus"]
            send("P")
            snapshot(lambda v: not v.get("preview"), "Media preview leaked after P")
            assert not active_placements, "Closing preview left visible image placements"
            assert len(uploads) == 3 and len(placements) >= 4, "Missing image/PDF uploads or resize placement"
            fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 140, 1400, 800))
            os.kill(child.pid, signal.SIGWINCH)
        send("/current.lua\r\t\x17l")
        snapshot(lambda v: not v.get("preview") and v["origin"], "Leaving Files leaked preview")
        send("\x17h")
        send("/src\rl")  # Expand src using actual l mapping
        expanded = snapshot(lambda v: "child.txt" in "\n".join(v["tree"]["lines"]), "Directory did not expand")
        assert expanded["directory_text"] in expanded["tree"]["lines"]
        assert expanded["directory_text"] in expanded["screen"]
        send("j\r")  # Open child in editor
        child_frame = snapshot(lambda v: v["current"].endswith("/src/child.txt") and v["origin"], "Tree opened in wrong window")
        send(toggle)
        snapshot(lambda v: not v.get("tree"), "Toggle did not close tree for nested file")
        send(toggle)
        nested = snapshot(lambda v: bool(v.get("tree")), "Toggle did not reopen tree for nested file")
        assert nested["origin"] and nested["origin_cursor"] == child_frame["origin_cursor"]
        assert nested["tree"]["selected"] == child_frame["current"], "Toggle did not expand and reveal nested current file"
        send("\x17hggf")  # Reveal the editor's file from the root row.
        snapshot(lambda v: v["tree"]["focus"] and v["tree"]["selected"] == child_frame["current"],
                 "Tree reveal did not select the editor's file while keeping focus in Files")
        send("gga")  # Select the root for creation.
        snapshot(lambda v: v["mode"] == "i" and not v["tree"]["focus"], "Create float did not receive focus")
        created, moved = fixture / "src/created.txt", fixture / "src/moved.txt"
        send("src/created.txt\r")
        snapshot(lambda v: created.exists() and v.get("tree", {}).get("focus"), "Create prompt failed")
        # Search selects the newly created node without relying on its row number.
        send("/created.txt\r")
        rename_key = "r" if integrated else "gR"
        send(rename_key)
        def rename_mode(mode):
            return lambda v: v["mode"] == mode and not v["tree"]["focus"] and "Rename:" in v["screen"]

        snapshot(lambda v: rename_mode("s")(v) and "Rename: src/created.txt" in v["screen"],
                 "Rename did not show a tree-relative path with the basename selected")
        send("\x1b")
        snapshot(rename_mode("n"), "Escape cancelled rename from Select mode")
        send("i")
        snapshot(rename_mode("i"), "Rename did not enter Insert mode")
        send("\x1b")
        snapshot(rename_mode("n"), "Escape cancelled rename from Insert mode")
        send("\x1b")
        snapshot(lambda v: created.exists() and v["tree"]["focus"],
                 "Escape did not cancel rename from Normal mode")
        send(rename_key)
        drain(0.2)
        send("moved")
        edited = snapshot(lambda v: rename_mode("i")(v) and "Rename: src/moved.txt" in v["screen"],
                          "Rename did not keep the relative path and suffix while editing")
        assert "Destination:" not in edited["screen"]
        send("\r")
        snapshot(lambda v: moved.exists() and not created.exists(), "Rename prompt failed")
        send("/moved.txt\r")
        for exists in (True, False):
            start = len(transcript)
            send("d")
            deadline = time.monotonic() + 3
            while b"Permanently delete " not in transcript[start:] and time.monotonic() < deadline:
                drain(0.05)
            assert b"Permanently delete " in transcript[start:], "Delete confirmation did not appear"
            send("\x1b[D")
            snapshot(lambda v: "Permanently delete " in v["screen"] and not v["tree"]["focus"],
                     "Left arrow removed the deletion question")
            if exists:
                send("\x1b[C")
                snapshot(lambda v: "Permanently delete " in v["screen"] and not v["tree"]["focus"],
                         "Right arrow removed the deletion question")
            send("\r")
            snapshot(lambda v: v["tree"]["focus"] and moved.exists() == exists,
                     "Delete confirmation applied the wrong answer")
        send(".")
        snapshot(lambda v: ".hidden" in "\n".join(v["tree"]["lines"]), "Hidden toggle failed")
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 100, 0, 0))
        os.kill(child.pid, signal.SIGWINCH)
        send("q")
        snapshot(lambda v: not v.get("tree"), "Tree close leaked state")
        if integrated:
            send(actions["reveal"])
            snapshot(lambda v: v.get("tree", {}).get("selected") == str(fixture / "src/child.txt"),
                     "Configured reveal mapping did not select the current file")
            send("hC")
            snapshot(lambda v: v.get("tree", {}).get("root") == str(fixture / "src"), "Tree root did not narrow")
            send(actions["cwd"])
            snapshot(lambda v: v.get("tree", {}).get("root") == str(fixture), "Working directory mapping did not reset root")
            send(actions["toggle"])
            snapshot(lambda v: not v.get("tree"), "Configured toggle did not close tree")
        if highlight_test:
            send(toggle)
            snapshot(lambda v: bool(v.get("tree")), "Files did not reopen for TeX highlight comparison")
            send("\x17h/style.tex\r\r")
            editor = snapshot(lambda v: v.get("editor_highlights", {}).get("treesitter")
                              and v["editor_highlights"]["cells"][0]["text"] == "u",
                              "Normal TeX buffer did not start Tree-sitter")["editor_highlights"]
            assert len({cell["attributes"] for cell in editor["cells"]}) >= 3, "Reference TeX buffer has no distinct token styles"
            send("\x17h/style.tex\r\t")
            frame = snapshot(lambda v: v.get("preview", {}).get("highlights", {}).get("treesitter")
                             and v["preview"]["highlights"]["cells"][0]["text"] == "u",
                             "TeX preview did not start Tree-sitter")
            highlights = frame["preview"]["highlights"]
            assert frame["tree"]["focus"], "Highlighting stole Files focus"
            assert highlights["filetype"] == editor["filetype"] == "tex"
            assert highlights["syntax"] == editor["syntax"] == ""
            assert highlights["clients"] == 0, "Preview attached a language server"
            assert len(editor["cells"]) == len(highlights["cells"])
            for original, preview_cell in zip(editor["cells"], highlights["cells"]):
                # Conceal can shift glyphs; compare styles at the same source byte.
                assert original["attributes"] == preview_cell["attributes"], (original, preview_cell)
            send("\x1bq")
            snapshot(lambda v: not v.get("tree") and not v.get("preview"), "TeX preview did not clean up")
        assert len(transcript) > 1000
        print("PTY" + (" (configured)" if configured else "") + ": rendered tree, folding/opening, create/rename prompts, hidden files, resize and cleanup, Tab single preview, P toggle and Escape" + (", real shared theme colors and transparency" if theme_test else "") + (", actual configured mappings and LSP dependencies" if integrated else "") + (", image/PDF uploads, placements and resize reuse" if image_test else "") + (", matching rendered TeX token colors and styles" if highlight_test else "") + " passed")
    finally:
        evidence = os.environ.get("NVIM_TEST_TMP")
        if evidence:
            destination = Path(evidence) / "file-tools-tui"
            destination.mkdir(parents=True, exist_ok=True)
            (destination / "terminal.log").write_bytes(transcript)
            for artifact in (snapshot_file, fixture / "nvim.log"):
                if artifact.exists():
                    shutil.copyfile(artifact, destination / artifact.name)
        send("\x1b:qa!\r")
        try:
            child.wait(timeout=3)
        except subprocess.TimeoutExpired:
            child.kill()
            child.wait()
        os.close(master)
        os.close(slave)
