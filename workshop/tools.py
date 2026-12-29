"""The two things Claude can do in the workshop: look closer at the photo, and build. Claude Code starts this and talks to it
over MCP (one line of JSON at a time); see `Maker.craft`.

    tools.py <folder>

The folder holds photo.png, job.json and perhaps cutout.png. Each build gets a numbered folder of its own in it. This program only
passes scripts along. Running them is left to `bench.py`, inside `bench.sb`.
"""

import base64
import json
import os
import shutil
import subprocess
import sys
import threading
import time

WORK = os.path.realpath(sys.argv[1])
HERE = os.path.dirname(os.path.realpath(__file__))
ENV = os.path.realpath(os.path.join(os.path.dirname(sys.executable), ".."))
PYTHON = os.path.realpath(sys.executable)
MOST_BUILDS, MOST_TRIES, MOST_ZOOMS = 6, 14, 8
TIME, MEMORY = 170, 9_000_000  # Seconds, and kilobytes.

TOOLS = [
    {
        "name": "build",
        "description": "Runs a complete Blender Python script in an empty scene and shows the result beside the photo. Always send the whole script, not a change to the last one.",
        "inputSchema": {"type": "object", "required": ["script"], "properties": {"script": {"type": "string"}}},
    },
    {
        "name": "zoom",
        "description": "Shows part of the photo enlarged, with a grid. All numbers are thousandths of the photo's width and height, from its top left.",
        "inputSchema": {
            "type": "object",
            "required": ["left", "top", "right", "bottom"],
            "properties": {k: {"type": "number"} for k in ("left", "top", "right", "bottom")},
        },
    },
]


class State:
    builds = tries = zooms = 0
    running = None


def bench(folder, *more):
    """Starts a job in the box, and makes sure it ends."""
    home = os.path.realpath(os.path.join(os.path.dirname(PYTHON), ".."))
    names = {"PYTHON": PYTHON, "PYTHON_HOME": home, "ENV": ENV, "TOOLS": HERE, "JOB": folder}
    command = ["/usr/bin/sandbox-exec"] + [x for k, v in names.items() for x in ("-D", f"{k}={v}")]
    command += ["-f", os.path.join(HERE, "bench.sb"), sys.executable, "-I", os.path.join(HERE, "bench.py"), folder, *more]
    p = subprocess.Popen(command, cwd=folder, env={"HOME": folder, "TMPDIR": folder, "PATH": "/usr/bin"}, stdin=subprocess.DEVNULL,
                         stdout=open(os.path.join(WORK, "bench.log"), "ab"), stderr=subprocess.STDOUT, start_new_session=True)
    # Read by the app, to end it if the user gives up on this one.
    with open(os.path.join(WORK, "pid"), "w") as f:
        f.write(str(p.pid))

    def watch():
        start = time.time()
        while p.poll() is None:
            used = subprocess.run(["/bin/ps", "-o", "rss=", "-p", str(p.pid)], capture_output=True, text=True).stdout.strip()
            if time.time() - start > TIME or int(used or 0) > MEMORY:
                p.kill()
            time.sleep(0.5)
        if not os.path.exists(os.path.join(folder, "craft.bin")) and not os.path.exists(os.path.join(folder, "failed.txt")):
            with os.fdopen(os.open(os.path.join(folder, "failed.txt"), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as f:
                f.write("stopped")

    t = threading.Thread(target=watch)
    t.start()
    return p, t


def prepared(name):
    folder = os.path.join(WORK, name)
    os.makedirs(folder)
    for f in ("photo.png", "cutout.png", "job.json"):
        if os.path.exists(os.path.join(WORK, f)):
            shutil.copy(os.path.join(WORK, f), folder)
    return folder


def left_by_script(path):
    """Opens a file that a script had a hand in. Never follows a link out of the folder."""
    return os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW), "rb")


def picture(path):
    with left_by_script(path) as f:
        return {"type": "image", "data": base64.b64encode(f.read()).decode(), "mimeType": "image/jpeg"}


def build(script):
    if State.builds >= MOST_BUILDS or State.tries >= MOST_TRIES:
        return ["That was the last build. The latest one that worked is what will be used. Finish now."], True
    if State.running:
        State.running.join()  # The last one is still being packed for the phone.
    State.tries += 1
    folder = prepared(str(State.tries))
    with open(os.path.join(folder, "script.py"), "w") as f:
        f.write(script)
    process, State.running = bench(folder)
    report = os.path.join(folder, "report.json")
    while not os.path.exists(report) and process.poll() is None:
        time.sleep(0.1)
    if not os.path.exists(report):
        return [f"It was stopped: a build may take {TIME} seconds and 9 GB. Make it simpler."], True
    with left_by_script(report) as f:
        r = json.load(f)
    printed = ["It printed:\n" + r["said"]] if r.get("said") else []
    if r.get("only"):
        return printed, False
    if not r.get("ok"):
        return ["\n".join(["The script failed.", str(r.get("error"))[:3000]] + printed)], True
    State.builds += 1
    w, d, h = r["size"]
    says = [f"Build {State.builds} of at most {MOST_BUILDS}. {w} wide, {d} deep, {h} high, in metres. {r['parts']} parts, {r['triangles']} triangles."]
    if r.get("match"):
        says.append(f"Its outline covers {r['match'] * 100:.0f}% of the photo's.")
        says.append("Top row: the photo, yours from the same place, and the two outlines (grey: both, red: only in the photo, blue: only in yours).")
    else:
        says.append("Top row: the photo, yours from the same place, and yours from above.")
    size = json.load(open(os.path.join(WORK, "job.json"))).get("size") or {}
    wrong = [f"{k} {size[k]:.3f}" for k, mine in (("width", w), ("depth", d), ("height", h)) if size.get(k) and abs(mine / size[k] - 1) > 0.03]
    if wrong:
        says.append(f"That doesn't fit the page, which says: {', '.join(wrong)}.")
    says.append("Bottom row: from behind, from the other side, then the close-up you asked for with look(), or from above.")
    says += ["Note: " + str(n)[:400] for n in r.get("notes", [])[:12]] + printed
    return ["\n".join(says), picture(os.path.join(folder, "sheet.jpg"))], False


def zoom(left, top, right, bottom):
    if State.zooms >= MOST_ZOOMS:
        return ["No more zooms. Build with what you know."], True
    State.zooms += 1
    folder = prepared(f"zoom{State.zooms}")
    process, watcher = bench(folder, "zoom", *[str(float(x)) for x in (left, top, right, bottom)])
    process.wait()
    watcher.join()
    path = os.path.join(folder, "zoom.jpg")
    if not os.path.exists(path):
        return ["Couldn't show that part. The numbers go from 0 to 1000, left before right and top before bottom."], True
    return [f"{left:.0f} to {right:.0f} across, {top:.0f} to {bottom:.0f} down. The grid has ten steps each way.", picture(path)], False


def answer(message):
    method, given = message.get("method"), message.get("params") or {}
    if method == "initialize":
        return {"protocolVersion": given.get("protocolVersion", "2025-06-18"), "capabilities": {"tools": {}}, "serverInfo": {"name": "workshop", "version": "1"}}
    if method == "tools/list":
        return {"tools": TOOLS}
    if method == "ping":
        return {}
    if method == "tools/call":
        a = given.get("arguments") or {}
        try:
            if given.get("name") == "build":
                said, bad = build(str(a["script"]))
            elif given.get("name") == "zoom":
                said, bad = zoom(*[float(a[k]) for k in ("left", "top", "right", "bottom")])
            else:
                said, bad = ["There's no such tool."], True
        except Exception as e:
            said, bad = [f"{type(e).__name__}: {e}"], True
        return {"content": [x if isinstance(x, dict) else {"type": "text", "text": x} for x in said], "isError": bad}
    return None


for line in sys.stdin:
    if not line.strip():
        continue
    m = json.loads(line)
    if "id" not in m:
        continue
    r = answer(m)
    out = {"jsonrpc": "2.0", "id": m["id"]}
    out |= {"result": r} if r is not None else {"error": {"code": -32601, "message": "No such method"}}
    sys.stdout.write(json.dumps(out) + "\n")
    sys.stdout.flush()
