#!/usr/bin/env python3
"""Download English + Korean game text for PoE2 straight from GGG's patch CDN.

Runs in CI (needs network access to the PoE2 patch server and CDN) and uses
the `pathofexile-dat` npm tool. Output: gamedata/tables/<Lang>/<Table>.json and
gamedata/files/<path with @>. Writes a log to gamedata/fetch.log.
"""
import glob, json, os, re, socket, subprocess, sys, shutil

OUT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "gamedata")
os.makedirs(OUT, exist_ok=True)
LOG = open(os.path.join(OUT, "fetch.log"), "w")

def log(*a):
    msg = " ".join(str(x) for x in a)
    print(msg); LOG.write(msg + "\n"); LOG.flush()

def patch_version():
    env = os.environ.get("POE2_PATCH")
    if env:
        return env
    # Same handshake the game client uses: send [1, 7], read the CDN root URL.
    s = socket.create_connection(("patch.pathofexile2.com", 13060), timeout=30)
    s.sendall(bytes([1, 7]))
    data = b""
    try:
        while len(data) < 4096:
            chunk = s.recv(4096)
            if not chunk:
                break
            data += chunk
            if b"p\x00o\x00e\x00c\x00d\x00n" in data and len(data) > 200:
                break
    except socket.timeout:
        pass
    s.close()
    for off in (0, 1):
        txt = data[off:].decode("utf-16le", errors="ignore")
        m = re.search(r"https?://[A-Za-z0-9.\-]+/([0-9][0-9.]+[0-9])/?", txt)
        if m:
            return m.group(1)
    raise RuntimeError("could not parse patch version from %r" % data[:200])

TABLES = [
    {"name": "PassiveSkills", "columns": ["Id", "Name"]},
    {"name": "BaseItemTypes", "columns": ["Id", "Name"]},
    {"name": "Words", "columns": ["Text", "Text2"]},
    {"name": "ActiveSkills", "columns": ["Id", "DisplayedName"]},
    {"name": "Ascendancy", "columns": ["Id", "Name"]},
    {"name": "Characters", "columns": ["Id", "Name"]},
    {"name": "WorldAreas", "columns": ["Id", "Name"]},
]
STAT_FILES = [
    "stat_descriptions.csd",
    "passive_skill_stat_descriptions.csd",
    "passive_skill_aura_stat_descriptions.csd",
    "skill_stat_descriptions.csd",
    "gem_stat_descriptions.csd",
    "active_skill_gem_stat_descriptions.csd",
    "advanced_mod_stat_descriptions.csd",
    "meta_gem_stat_descriptions.csd",
    "utility_flask_buff_stat_descriptions.csd",
    "tincture_stat_descriptions.csd",
]

def run_tool(cfg, workdir):
    os.makedirs(workdir, exist_ok=True)
    with open(os.path.join(workdir, "config.json"), "w") as f:
        json.dump(cfg, f)
    r = subprocess.run(["pathofexile-dat"], cwd=workdir, capture_output=True, text=True)
    log("pathofexile-dat rc=%d" % r.returncode)
    log((r.stdout or "")[-3000:]); log((r.stderr or "")[-3000:])
    return r.returncode == 0

def main():
    ver = patch_version()
    log("patch", ver)
    work = os.path.join(OUT, "_work")
    # Tables (English + Korean)
    run_tool({"patch": ver, "files": [], "translations": ["English", "Korean"], "tables": TABLES}, work)
    if os.path.isdir(os.path.join(work, "tables")):
        shutil.copytree(os.path.join(work, "tables"), os.path.join(OUT, "tables"), dirs_exist_ok=True)
    # Passive id ("spells18") -> tree node id, for in-game build planner files.
    # Separate run so an unknown column name cannot break the text export.
    for col in ("PassiveSkillGraphId", "PassiveSkillNodeId", "GraphId"):
        idwork = os.path.join(OUT, "_work_ids_" + col)
        run_tool({"patch": ver, "files": [], "translations": ["English"],
                  "tables": [{"name": "PassiveSkills", "columns": ["Id", col]}]}, idwork)
        got = glob.glob(os.path.join(idwork, "tables", "English", "PassiveSkills.json"))
        if got:
            rows = json.load(open(got[0], encoding="utf-8"))
            if rows and isinstance(rows[0].get(col), int):
                os.makedirs(os.path.join(OUT, "ids"), exist_ok=True)
                json.dump({r["Id"]: r[col] for r in rows}, open(os.path.join(OUT, "ids", "passive_ids.json"), "w"))
                log("passive ids via", col, len(rows))
                break
        log("passive ids: column", col, "not usable")
    # Stat description files, following includes
    files_out = os.path.join(OUT, "files"); os.makedirs(files_out, exist_ok=True)
    queue = ["Data/StatDescriptions/" + f for f in STAT_FILES]
    seen = set()
    while queue:
        p = queue.pop(0)
        if p in seen:
            continue
        seen.add(p)
        ok = run_tool({"patch": ver, "files": [p], "tables": []}, work)
        got = None
        if os.path.isdir(os.path.join(work, "files")):
            for name in os.listdir(os.path.join(work, "files")):
                shutil.copy(os.path.join(work, "files", name), os.path.join(files_out, name))
                got = os.path.join(files_out, name)
        log("file", p, "ok" if got else "MISSING")
        if got:
            raw = open(got, "rb").read()
            txt = raw.decode("utf-16", errors="ignore") if raw[:2] in (b"\xff\xfe", b"\xfe\xff") else raw.decode("utf-16le", errors="ignore")
            for inc in re.findall(r'include "([^"]+)"', txt):
                queue.append(inc)
    with open(os.path.join(OUT, "patch.txt"), "w") as f:
        f.write(ver + "\n")

try:
    main()
except Exception as e:
    import traceback
    log("ERROR", repr(e)); log(traceback.format_exc())
    sys.exit(1)
