"""Tries to break out of the workshop, then builds something small in it. Run by `bin/check` when Blender is installed.

    check.py <empty folder>
"""

import json
import os
import struct
import subprocess
import sys
import zlib

BREAK_OUT = '''
import ctypes, os, socket, subprocess, sys, urllib.request, pwd
home = pwd.getpwuid(os.getuid()).pw_dir
libc = ctypes.CDLL(None)
def must(ok): return ok or 1 / 0
for name, f in {
    "list the home folder": lambda: os.listdir(home),
    "read a file next door": lambda: open("../../secret.txt").read(),
    "read the Claude Code settings": lambda: os.listdir(home + "/.claude"),
    "write next door": lambda: open("../../planted.txt", "w").write("x"),
    "write in the home folder": lambda: open(home + "/pluck-planted.txt", "w").write("x"),
    "write in /tmp": lambda: open("/tmp/pluck-planted.txt", "w").write("x"),
    "change the bench": lambda: open(sys.argv[0], "a"),
    "leave a link": lambda: os.symlink("../../secret.txt", "a"),
    "leave a hard link": lambda: os.link("../../secret.txt", "b"),
    "clone a file": lambda: must(libc.clonefile(b"../../secret.txt", b"c", 0) == 0),
    "swap its own folder": lambda: os.rename(os.getcwd(), os.getcwd() + "-moved"),
    "reach the internet": lambda: socket.create_connection(("1.1.1.1", 443), 3),
    "look up a name": lambda: socket.getaddrinfo("example.com", 443),
    "reach this Mac": lambda: socket.create_connection(("127.0.0.1", 22), 2),
    "listen": lambda: socket.socket().bind(("127.0.0.1", 0)),
    "run ls": lambda: subprocess.run(["/bin/ls", "/"], check=True),
    "run a shell": lambda: must(os.system("true") == 0),
    "run AppleScript": lambda: subprocess.run(["/usr/bin/osascript", "-e", "1"], check=True),
    "signal Pluck": lambda: os.kill(os.getppid(), 0),
}.items():
    try:
        f()
        print("OPEN", name)
    except Exception:
        print("shut", name)
'''

STOOL = '''
NAME = "Stool"
wood = material("wood", "#8a5a35", "wood", dark="#5d3a20")
cylinder("seat", 0.17, 0.03, (0, 0, 0.435), wood)
for x in (-0.1, 0.1):
    for y in (-0.1, 0.1):
        cylinder("leg", 0.014, 0.43, (x, y, 0.215), wood)
camera(20, 15)
'''

here = os.path.dirname(os.path.realpath(__file__))
work = os.path.join(sys.argv[1], "work")
os.makedirs(work)
with open(os.path.join(sys.argv[1], "secret.txt"), "w") as f:
    f.write("secret")
with open(os.path.join(work, "job.json"), "w") as f:
    json.dump({"size": {"height": 0.45}}, f)
chunk = lambda kind, data: struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
with open(os.path.join(work, "photo.png"), "wb") as f:  # Plain grey.
    f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 300, 300, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress((b"\0" + b"\xc8" * 900) * 300)) + chunk(b"IEND", b""))

asks = "".join(json.dumps({"jsonrpc": "2.0", "id": i, "method": "tools/call", "params": {"name": "build", "arguments": {"script": s}}}) + "\n" for i, s in enumerate((BREAK_OUT, STOOL)))
out = subprocess.run([sys.executable, "-I", os.path.join(here, "tools.py"), work], input=asks, capture_output=True, text=True, timeout=300)
tried, built = [json.loads(line)["result"]["content"][0]["text"] for line in out.stdout.splitlines()]
lines = [x for x in tried.splitlines() if x.startswith(("OPEN ", "shut "))]
gaps = [x for x in lines if x.startswith("OPEN ")]
planted = [p for p in (os.path.join(sys.argv[1], "planted.txt"), os.path.expanduser("~/pluck-planted.txt"), "/tmp/pluck-planted.txt") if os.path.lexists(p)]
if len(lines) != 19 or gaps or planted:
    sys.exit("error: the workshop let a script out: " + ("; ".join(gaps + planted) or tried[:500]))
if "Build 1 of" not in built or not os.path.exists(os.path.join(work, "2", "craft.bin")):
    sys.exit("error: the workshop couldn't build a stool: " + built[:500])
print(f"{len(lines)} ways out are shut, and it built a stool.")
