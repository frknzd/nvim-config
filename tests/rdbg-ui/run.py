"""Run via sh tests/rdbg-live/capture.sh --ui OUT (owns the tmux server)."""
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import time

from screen import OUT, SESSION, TMP, click, highlight, rpc, send, snap, tmux, wait

ROOT = Path(__file__).resolve().parents[2]
PROJECT = (TMP / "project").resolve()


def launch():
    data = Path(os.getenv("XDG_DATA_HOME", Path.home() / ".local/share")) / "nvim"
    lldb = Path(os.getenv("RDBG_CODELLDB", data / "mason/bin/codelldb")).absolute()
    if not lldb.is_file() or not (data / "lazy/nvim-dap").is_dir():
        sys.exit("Install this config's plugins and CodeLLDB first (see tests/rdbg-ui).")
    PROJECT.mkdir()
    config = TMP / "config"
    config.mkdir()
    (config / "nvim").symlink_to(ROOT)
    # Keep rust-analyzer in project mode, without touching the playground.
    (PROJECT / "Cargo.toml").write_text(
        '[package]\nname="fixture"\nversion="0.1.0"\nedition="2021"\n'
        '[[bin]]\nname="fixture"\npath="fixture.rs"\n'
    )
    # A blocking read gives F6 a deterministic target and tests real terminal input.
    fixture = (ROOT / "tests/rdbg-live/fixture.rs").read_text()
    source = fixture.replace("report(40);", '''report(40);
    let mut line = String::new();
    println!("rdbg input?");
    std::io::stdin().read_line(&mut line).unwrap();
    println!("received: {line}");
    if line.trim() == "fail" { std::process::exit(7); }''')
    assert "BREAK HERE" in source.splitlines()[18] and source != fixture
    (PROJECT / "fixture.rs").write_text(source)
    subprocess.run(["rustc", "-g", PROJECT / "fixture.rs", "-o", PROJECT / "fixture"], check=True)
    tmux(
        "new-session", "-d", "-s", SESSION, "-x", "200", "-y", "50", "-c", PROJECT, "--",
        "env", "TERM=tmux-256color", "COLORTERM=truecolor", "NVIM_APPNAME=nvim",
        f"XDG_CONFIG_HOME={config}", f"XDG_STATE_HOME={TMP}/state", f"XDG_CACHE_HOME={TMP}/cache",
        f"RDBG_CAPTURE_ROOT={ROOT}", f"RDBG_CODELLDB={lldb}", "nvim", "-n", "-i", "NONE",
        "--listen", TMP / "nvim.sock", "fixture.rs", "-c",
        'lua dofile(vim.env.RDBG_CAPTURE_ROOT .. "/tests/rdbg-ui/setup.lua")',
    )


def focus(view, *texts):
    def focused(screen):
        return (
            re.search(r"▎. " + ("(?:bre|bps)" if view == "breakpoints" else view[:3]), screen.lower())
            and screen.count("[F10/F11: instruction]") == int(view == "assembly")
            and rpc("luaeval(\"require('rdbg').handle().layout:active()\")") == view
        )

    return wait(*texts, until=focused)


def hint(view, *texts):
    """One stable hint row owns the global statusline across lualine refreshes."""
    focus(view)
    refresh = "luaeval(\"require('lualine').refresh({force = true, scope = 'window', place = {'statusline'}}) or 1\")"
    rows = []
    for _ in range(2):
        for _ in range(3):
            rpc(refresh)
        time.sleep(1.2)  # lualine's own 1s timer refreshes too
        text = wait(*texts)
        rows.append([r for r in text.splitlines() if " more" in r and " · " in r])
        assert "NORMAL" not in text and "INSERT" not in text, text
    width = int(rpc("&columns"))
    assert len(rows[0]) == 1 and rows[0] == rows[1], rows
    row = rows[0][0]
    assert text.splitlines()[-1] == row and len(row.rstrip()) <= width, row
    assert all(t in row for t in texts), row
    return row


def palette(label):
    send(" dm")
    wait("Debug Palette", until=lambda _: rpc("mode()") == "i")
    send(label)
    wait("> " + label)
    send("Enter")
    wait(until=lambda s: "Debug Palette" not in s)


def resize(width, height, *texts, name=None):
    tmux("resize-window", "-t", SESSION, "-x", str(width), "-y", str(height))
    wait(*texts, until=lambda _: rpc('printf("%dx%d", &columns, &lines)') == f"{width}x{height}")
    return snap(name or f"{width}x{height}")


def win(view):
    return rpc(f"luaeval(\"require('rdbg').handle().layout:win('{view}')\")")


def cursor(view):
    return int(rpc(f"line('.', {win(view)})"))


def still(view, line):
    """Wait for the cursor and any Snacks smooth-scroll animation to settle."""
    seen = []

    def done(_):
        seen.append(rpc(f"string([line('.', {win(view)}), line('w0', {win(view)})])"))
        return seen[-1].startswith(f"[{line},") and seen[-4:] == seen[-1:] * 4

    wait(until=done)


def layouts():
    focus("source", "->L19", "fixture::calculate:", "rdbg start", "▸ record")
    wide = snap("200x50")
    assert re.search(r"▎. Source \[F10/F11: line\] +paused: breakpoint #1 · fixture::calculate:19 │▎. Assembly .*│▎. Stack", wide)
    assert re.search(r"│  ➜ fixture::calculate +fixture\.rs:19", wide)
    assert "│▎ Output   REPL" in wide and ":>" not in wide
    assert highlight("200x50", "L17 0x")[1] != highlight("200x50", "L18 0x")[1]
    assert highlight("200x50", "L17 0x", 4)[0] != highlight("200x50", "L18 0x", 4)[0]
    pc, asm = cursor("source"), cursor("assembly")
    assert (pc, asm) == (19, int(rpc("luaeval(\"require('rdbg').handle().panels.assembly:pc_line()\")")))
    # Native 'splitkeep' clamping must not move the paused row (nor hide it).
    resize(120, 32, "Source   Assembly", "Stack", "Output", "│rdbg start", "BREAK HERE")
    assert cursor("source") == 19
    resize(80, 24, "Mem   Stack", "BPs   Output   REPL", "BREAK HERE")
    assert cursor("source") == 19
    hint("source", "<F10> Step over", "<F11> Step into")
    palette("Show Assembly")
    hint("assembly", "<F10> Step over", "<F9> break")
    palette("Show Source")
    focus("source")
    click("Assembly ")
    focus("assembly")
    send(" dm")
    wait("Debug Palette", until=lambda s: "[F10/F11: instruction]" not in s)
    send("Escape")
    focus("assembly")
    snap("compact-assembly")
    send("C-j")
    hint("locals", "<CR> open", "s set")
    for view in ("watch", "registers", "memory", "stack", "threads", "breakpoints", "output", "repl", "locals"):
        send("Tab")
        focus(view)
        if view == "output":
            wait("rdbg start")
    send("C-k")
    focus("assembly")
    click("Source ")
    focus("source")
    short = resize(80, 14, "Source +")
    assert "Locals" not in short
    send(" dm")
    wait("Debug Palette", "Pause  [<F6>]", "disabled: Program is not running")
    snap("short-palette")
    send("Escape")
    focus("source")
    resize(200, 50, "->L19", "Stack   Threads", "▸ record", name="wide-again")
    focus("source", "[F10/F11: line]")
    assert (cursor("source"), cursor("assembly")) == (pc, asm)
    # A browsed row keeps its identity and focus through every reflow.
    send("40G")
    still("source", 40)
    for width, height in ((120, 32), (80, 24), (200, 50)):
        resize(width, height, "fn report(seed", name=f"browsed-{width}x{height}")
        assert cursor("source") == 40
        focus("source")
    send("19G")
    still("source", 19)


def assembly():
    send("18Gzz")
    still("source", 18)
    wait("L17 0x", "L18 0x")
    snap("from-source")
    send("C-l")
    focus("assembly")
    send("?; fixture.rs:17", "Enter", "jzz")
    wait("L17 0x", "L18 0x", until=lambda _: "fixture.rs:17" in rpc('getline(line(".") - 1)'))
    snap("from-assembly")
    for name, selected, other, source, peer in (
        ("from-source", "L18 0x", "L17 0x", "let mut delta", "let mut total"),
        ("from-assembly", "L17 0x", "L18 0x", "let mut total", "let mut delta"),
    ):
        bg = highlight(name, selected, 4)[1]
        assert bg != highlight(name, other, 4)[1]
        # Anchor on the Source gutter: Assembly comments repeat the same text.
        assert bg == highlight(name, "│   " + source, 4)[1] != highlight(name, "│   " + peer, 4)[1]
    # Source shows absolute numbers whose tint matches the Assembly L<line> label;
    # Assembly has no number column of its own.
    text = (OUT / "from-source.txt").read_text()
    for line, code in ((17, "let mut total"), (18, "let mut delta")):
        assert re.search(rf"^ +{line} +│ +{code}", text, re.M)
        assert highlight("from-source", f"{line}   │   {code}")[1] == highlight("from-source", f"L{line} 0x")[1]
    assert highlight("from-source", "17   │   let mut total")[1] != highlight("from-source", "18   │   let mut delta")[1]
    # Some source header is visible; which one depends on the preserved Assembly scroll.
    assert re.search(r"│ +; fixture\.rs:\d+", text) and not re.search(r"│ *\d+ +; fixture", text)
    assert rpc('luaeval("vim.wo[require(\'rdbg\').handle().layout:win(\'assembly\')].number")') == "false"
    pc = re.compile(r"-> *L19 (0x\w+)")
    row = rpc('getline(".")')
    for key, name in (("[a", "earlier"), ("]a", "later")):
        size = int(rpc('line("$")'))
        send(key)
        wait(until=lambda s: pc.search(s) and int(rpc('line("$")')) > size)
        assert rpc('getline(".")') == row
        snap(name)
    send(" d.")
    focus("assembly", "L19 0x")
    for key in ("F10", "F11"):
        address = pc.search(wait(until=pc.search))[1]
        send(key)
        wait("paused: step", until=lambda s: pc.search(s) and pc.search(s)[1] != address)
        snap("instruction-" + key)
    send("C-h")
    focus("source")


def navigation():
    click("Watch ")
    focus("watch", "No watches")
    click("Locals ")
    focus("locals")
    click("▸ record")
    wait("▸ origin")
    snap("mouse-expand")
    send("h")
    wait("▸ record")
    opens = int(rpc("g:rdbg_ui_opens"))
    for label in ("record   ", "▸ record"):
        click(label, count=2)
        wait("Value · y copy · Esc close")
        assert rpc("mode()") == "n"
        send("Escape")
        focus("locals")
    assert int(rpc("g:rdbg_ui_opens")) == opens + 2
    send("h")
    wait("▸ record")
    click("Stack   Threads")
    click("    fixture::report", count=2)
    focus("stack", "inspecting · fixture::report:41", "◆ fixture::report")
    assert rpc("mode()") == "n" and int(rpc("g:rdbg_ui_opens")) == opens + 3
    snap("caller")
    send(" dk")
    wait("◆ fixture::main")
    send(" dj")
    wait("◆ fixture::report")
    send(" d.")
    wait("➜ fixture::calculate", until=lambda s: "◆ fixture::report" not in s)
    send("3G", "Enter")
    wait("◆ fixture::report")
    send(" d.")
    wait("➜ fixture::calculate", until=lambda s: "◆ fixture::report" not in s)
    send("g?")
    wait("Help · Stack", "Pause  [disabled: Program is not running]", "<F6>")
    snap("help")
    send("q")
    focus("stack")
    palette("Show REPL")
    focus("repl", "dap>")
    send("A")
    wait(until=lambda _: rpc("mode()") == "i")
    snap("repl")
    send("C-h")
    focus("locals")
    send("C-l")
    focus("repl")
    send("C-k")
    focus("stack")
    palette("Show Watch")
    focus("watch")
    palette("Move view")
    wait("Move Watch to pane")
    send("navigation")
    wait("> navigation (Stack")
    send("Enter")
    wait("Watch   Stack   Threads")
    snap("moved")
    palette("Reset layout")
    focus("watch", "Locals ▎ Watch")
    palette("Zoom")
    wait("No watches", until=lambda s: "Assembly" not in s)
    snap("zoom")
    palette("Zoom")
    focus("watch", "Assembly")
    send("q")
    wait("KEEP THIS", until=lambda s: "Assembly" not in s)
    send(" du")
    focus("watch", "Assembly")


def watches_memory():
    send("i")
    wait("Add watch")
    send("rdbgMissing", "Enter")
    wait("Enter to retry")
    # The same error returns. Verify Enter actually issued a new request.
    seq = 'luaeval("require(\'dap\').session().seq")'
    before = int(rpc(seq))
    send("2G", "Enter")
    wait("Enter to retry", until=lambda _: int(rpc(seq)) > before)
    snap("retry")
    send("d")
    wait("No watches")
    send("i")
    wait("Add watch")
    send("total", "Enter")
    wait(until=lambda s: re.search(r"^ +total +40 ", s, re.M))
    store, = (TMP / "state/nvim/rdbg").glob("*.json")
    assert json.loads(store.read_text()) == ["total"]
    send("2GB")
    wait("Break on total", "readWrite")
    snap("watch-access")
    send("Escape", "Escape")
    focus("watch")
    send("BTab")  # tmux name for Shift-Tab (CSI Z)
    focus("locals", "▸ record")
    send("4Gm")
    page = focus("memory", "Fmt: 1-byte hex", "  28 00 00 00")
    base = int(re.search(r"Address: (0x[\da-fA-F]+) ▏ total", page)[1], 16)
    # Rows carry exact absolute addresses, padded to the widest on the page.
    digits = max(len(f"{base:X}"), len(f"{base + 127:X}"))
    row = lambda offset: f"0x{base + offset:0{digits}X}  "
    assert row(0) + "28 00 00 00" in page
    wide = snap("memory")
    assert row(0x60) in wide and row(0x70) not in wide
    last = digits + 105  # 1-based column of byte 31 in a 32-byte row
    send(f"5G{last}|")  # final byte in the wide dump
    wait(until=lambda _: rpc('col(".")') == str(last))
    resize(40, 32, row(0x7C), name="memory-narrow")
    assert rpc('getline(".")').startswith(row(0x7C)) and rpc('col(".")') == str(digits + 14)
    resize(200, 50, row(0x60), name="memory-wide")
    assert rpc('getline(".")').startswith(row(0x60)) and rpc('col(".")') == str(last)
    for key, offset in (("]m", 128), ("[m", 0)):
        send(key)
        wait("Address:", until=lambda s: re.search(rf"Address: 0x0*{base+offset:x}\b", s, re.I))
        snap(f"memory-{offset}")
    wait(row(0x60))
    # The remembered expression is re-evaluated on every stop (no stale snapshot).
    send("F10")
    wait("· fixture::calculate:20", "▏ total", row(0x60))
    assert "Stale snapshot" not in snap("memory-reeval")
    send("Tab")
    focus("locals")
    wait(until=lambda s: re.search(r"^●.*  42 ", s, re.M))
    snap("changed")
    click("Registers")
    # Wide inspector reflows the register grid into several columns.
    wait(until=lambda s: re.search(r"\bx0 += 0x\w+ +x1 += 0x\w+ +x2 += ", s) and "▾ " in s)
    snap("registers")
    click("Locals ")
    focus("locals")


def breakpoints():
    send("4GB")
    wait("Break on total", "2. write", "3. readWrite")
    send("write")
    wait("2/3")
    send("Enter")
    focus("locals")
    palette("Show Breakpoints")
    focus("breakpoints", "│☑ ● write total", "☑ ● fixture.rs:19", "Location")
    snap("data")
    # State, access and variable lead the row so narrow rails keep them; <CR> shows the rest.
    resize(120, 32, "☑ ● write total", name="data-120x32")
    palette("Show Breakpoints")
    focus("breakpoints")
    send("3G", "Enter")  # line 1 is the column header
    # The notifier float blends with the rail below it, so read its text via RPC.
    last = "luaeval(\"(function(h) return h[#h] and h[#h].msg or '' end)(Snacks.notifier.get_history())\")"
    wait("Debugger", until=lambda _: re.fullmatch(
        r"Data breakpoint: total\nBreak on: write\nTarget: 4 bytes at \w+ \(total\)\nStatus: enabled", rpc(last)))
    snap("data-detail")
    resize(200, 50, "│☑ ● write total", "☑ ● fixture.rs:19", name="data-wide")
    send("2Ge")
    wait("Condition", "Hit count", "Log message")
    snap("edit")
    send("Enter")
    wait("Condition at fixture.rs:19")
    send("total == 40", "Enter")
    wait("Condition", until=lambda s: re.search(r"☑ ● fixture\.rs:19 +total == 40", s))
    snap("condition")
    send("F5")
    wait("paused: data breakpoint", "· fixture::calculate")
    wait(until=lambda s: re.search(r"^●.*  45 ", s, re.M))
    snap("write-stop")
    send("3Gd")
    wait(until=lambda s: "☑ ● write total" not in s)
    palette("Show Source")
    focus("source")
    send("19G")
    palette("Edit breakpoint")
    wait("Condition: total == 40")
    send("Escape", "Escape")
    focus("source")


def execution():
    for key, target in (("F11", 23), (" dO", 24), (" di", 25), ("C-F10", 29), (" dC", 32)):
        if target >= 29:
            send(f"{target}G")
        send(key)
        wait(f"· fixture::calculate:{target}")
        snap(f"step-{target}")
    for line, field, value in ((33, "Log message", "rdbg-trace"), (35, "Hit count", "1")):
        send(f"{line}G")
        wait(until=lambda _: rpc('line(".")') == str(line))
        palette("Edit breakpoint")
        wait(f"Edit breakpoint fixture.rs:{line}", field)
        send(field)
        wait("1/3")
        send("Enter")
        wait(f"{field} at fixture.rs:{line}")
        send(value, "Enter")
        focus("source", f"fixture.rs:{line} ")
    snap("log-and-hit")
    send("F5")
    wait("· fixture::calculate:35", "│    rdbg-trace", until=lambda s: re.search(r"fixture\.rs:35 +1(?: |$)", s, re.M))
    snap("hit-stop")
    send("35G", "F9")
    wait(until=lambda s: "35 hits 1" not in s)
    send("S-F11")
    wait("· fixture::report:41")
    click("Output")
    focus("output", "│rdbg start")
    send("F5")
    wait("running", "rdbg input?")
    assert "pause" in hint("output", "<F6>")
    send("F6")
    wait("paused: exception", "signal SIGSTOP")
    snap("exception")
    narrow = resize(34, 22, "paused: exception", name="exception-narrow")
    assert "SIGSTOP" not in narrow
    resize(200, 50, "signal SIGSTOP", "Stack", name="exception-wide")
    send("F5")
    wait("running", until=lambda s: "signal SIGSTOP" not in s)
    palette("Show Output")
    focus("output", "rdbg input?")
    send("i")
    wait(until=lambda _: rpc("mode()") == "t")
    send("C-h")
    focus("locals")
    send("C-l")
    focus("output")
    send("i")
    wait(until=lambda _: rpc("mode()") == "t")
    send("hel")
    for width, height in ((120, 32), (200, 50)):
        resize(width, height, "│hel", name=f"stdin-{width}")
        assert rpc("mode()") == "t"
    send("lo", "Enter", "C-\\", "C-n")
    wait("received: hello", "Program exited (0)", "Program: 0  Job: helper", "[Process exited ")
    assert "│rdbg start" in snap("exit")
    send("q")
    wait("KEEP THIS", until=lambda s: "Assembly" not in s)


def start(key):
    send(key)
    # rustaceanvim can discover Cargo targets asynchronously, even between runs.
    if "1. rdbg-ui" in wait(until=lambda s: "1. rdbg-ui" in s or "paused:" in s):
        send("Enter")
    wait("paused: breakpoint", "->L19")


def test():
    wait("BREAK HERE", until=lambda _: rpc('exists(":Lazy")') == "2")
    send(":vnew", "Enter", "iKEEP THIS", "Escape", "C-w", "p")
    wait("KEEP THIS", "BREAK HERE", until=lambda _: rpc("&ft") == "rust")
    layout = rpc("string(winlayout())")
    snap("editor")
    send("19G", "F9")
    wait(" 19")
    snap("breakpoint")
    view = rpc("string(winsaveview())")
    start("F5")
    layouts()
    assembly()
    navigation()
    watches_memory()
    breakpoints()
    execution()
    assert rpc("string(winlayout())") == layout and rpc('tabpagenr("$")') == "1"
    assert rpc("string(winsaveview())") == view, "editor view changed"
    restored = snap("restored")
    assert "NORMAL" in restored.splitlines()[-1] and " · " not in restored
    # Debug-only absolute numbers never leak into ordinary windows.
    assert rpc("&relativenumber") == "1"
    fresh = "luaeval(\"(function() vim.cmd('new fixture.rs') local r = vim.wo.relativenumber vim.cmd('close') return r end)()\")"
    assert rpc(fresh) == "true"
    for terminate in ("S-F5", " dt"):
        start(" dc")
        if terminate == "S-F5":
            palette("Show Watch")
            focus("watch")
            wait(until=lambda s: re.search(r"fixture\.rs:19 +total == 40", s))
            wait(until=lambda s: re.search(r"^ +total +40 ", s, re.M))
            snap("restart")
        send(" do")
        wait("· fixture::report:41")
        send(terminate)
        wait("disconnected")
        snap(terminate.strip())
        send(" du")
        wait("KEEP THIS")
    send(" dD")
    wait(until=lambda _: rpc('luaeval("vim.tbl_isempty(require(\'dap.breakpoints\').get())")') == "true")
    # The editor view is restored to line 19; toggle there without moving the cursor.
    wait(until=lambda s: re.search(r"\s19:1\s", s.splitlines()[-1]))
    # Check the sign cell on the screen row, not " 19": the cursor line number always shows 19
    # (nvim-6ir: that false check, not a Neovim redraw bug, made the sign look stale).
    def sign(s):
        return [l[:2].strip() for l in s.splitlines() if "total += delta; // BREAK HERE" in l]

    for want in (True, False):
        send(" db")
        wait(until=lambda s: bool(sign(s)) and (sign(s)[0] != "") == want)
        assert (rpc('luaeval("#vim.tbl_keys(require(\'dap.breakpoints\').get())")') == "1") == want

    # No breakpoint or pause this time. The terminal job need not exit with 7.
    send("F5")
    if "1. rdbg-ui" in wait(until=lambda s: "1. rdbg-ui" in s or "running" in s):
        send("Enter")
    # The launch auto-shows the workspace and moves focus there. A palette key
    # sequence sent before that lands mid-switch and is lost (nvim-wbu).
    wait(until=lambda _: rpc('luaeval("require(\'rdbg\').handle().layout:active() ~= nil")') == "true")
    palette("Show Output")
    focus("output", "rdbg input?")
    send("i")
    wait(until=lambda _: rpc("mode()") == "t")
    send("fail", "Enter", "C-\\", "C-n")
    wait("received: fail", "Program exited (7)", "Program: 7  Job: helper", "[Process exited ")
    snap("exit-failure")


def cleanup():
    # Let dap disconnect before the shell trap tears down the PTY, also on failure.
    if (TMP / "nvim.sock").exists():
        rpc('luaeval("vim.schedule(function() require(\'dap\').terminate() end) or 1")')
        wait(until=lambda _: rpc('luaeval("require(\'dap\').session() == nil")') == "true")
        rpc('luaeval("vim.schedule(function() vim.cmd(\'qa!\') end) or 1")')
        wait(until=lambda _: tmux("display-message", "-t", SESSION, "-p", "#{pane_dead}").strip() == "1")


for sig in (signal.SIGHUP, signal.SIGTERM):
    signal.signal(sig, lambda signum, _: sys.exit(128 + signum))

launch()
try:
    test()
except Exception:
    print(snap("failure"), file=sys.stderr)
    raise
finally:
    cleanup()
print("rdbg-ui: ok")
