"""Assertions against tmux's rendered screen, not Neovim highlights or buffers."""
import os
from pathlib import Path
import re
import subprocess
import sys
import time

TMP, OUT = map(Path, sys.argv[1:])
SESSION = f"rdbg-ui-{os.getpid()}"
TIMEOUT = int(os.environ.get("RDBG_CAPTURE_TIMEOUT", "10"))


def tmux(*args):
    return subprocess.check_output(
        ["tmux", "-S", TMP / "tmux.sock", "-f", TMP / "tmux.conf", *args], text=True
    )


def send(*keys):
    tmux("send-keys", "-t", SESSION, *keys)


def rpc(expr):
    return subprocess.check_output(
        ["nvim", "--server", TMP / "nvim.sock", "--remote-expr", expr],
        text=True, stderr=subprocess.STDOUT, timeout=4,
    ).strip()


def screen():
    return tmux("capture-pane", "-t", SESSION, "-p")


def wait(*texts, until=lambda s: True):
    end = time.monotonic() + TIMEOUT
    while time.monotonic() < end:
        text = screen()
        if all(t in text for t in texts) and until(text):
            return text
        time.sleep(.05)
    raise AssertionError(f"timeout waiting for {texts}")


def click(label, count=1):
    # The fixture rows used for SGR clicks contain only single-column glyphs.
    for y, line in enumerate(wait(label).splitlines(), 1):
        if label in line:
            x = line.index(label) + 1
            send("-l", f"\033[<0;{x};{y}M\033[<0;{x};{y}m" * count)
            return


def snap(name):
    print(name, flush=True)
    ansi = tmux("capture-pane", "-t", SESSION, "-p", "-e")
    (OUT / f"{name}.ansi").write_text(ansi)
    text = re.sub(r"\033\[[\d;:]*m", "", ansi)
    (OUT / f"{name}.txt").write_text(text)
    return text


def highlight(name, label, offset=0):
    """RGB pair at the first matching text cell (+offset); SGR spans rows."""
    pos = (OUT / f"{name}.txt").read_text().index(label) + offset
    colors = {38: None, 48: None}
    ansi = (OUT / f"{name}.ansi").read_text()
    for token in re.split(r"(\033\[[\d;:]*m)", ansi):
        if not token.startswith("\033["):
            if pos < len(token):
                assert all(colors.values()), f"missing truecolor at {name}:{label}"
                return colors[38], colors[48]
            pos -= len(token)
            continue
        codes = iter(int(n or 0) for n in token[2:-1].replace(":", ";").split(";"))
        for code in codes:
            if code == 0:
                colors = {38: None, 48: None}
            elif code in (39, 49):
                colors[code - 1] = None
            elif code in (38, 48, 58):
                mode = next(codes)
                rgb = tuple(next(codes) for _ in range(3 if mode == 2 else 1))
                if code in colors:
                    colors[code] = rgb if mode == 2 else None
    raise AssertionError(f"no cell {label} in {name}")
