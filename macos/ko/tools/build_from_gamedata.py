#!/usr/bin/env python3
"""Turn the official English/Korean game text (fetch_gamedata.py output) into
overlay dictionaries:

  data/ko_names_game.lua  English name -> Korean name (passives, items, gems,
                          uniques, skills, classes, ascendancies)
  data/ko_stats_game.lua  { English template, Korean template } with '#' for
                          numbers and '{#n}' for "the n-th number of the English
                          line" (Korean word order can differ)

Usage: build_from_gamedata.py <gamedata dir> <out data dir>
"""
import json, os, re, sys, glob, collections

src, out = sys.argv[1], sys.argv[2]
report = []

def lua_str(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'

# ---------------------------------------------------------------- names
names = {}
def add_name(en, ko):
    if not isinstance(en, str) or not isinstance(ko, str):
        return
    en = en.strip(); ko = ko.strip()
    if en and ko and en != ko and not en.startswith("[DNT") and re.search(r"[A-Za-z]", en):
        names.setdefault(en, ko)

def table(lang, name):
    for cand in glob.glob(os.path.join(src, "tables", lang, name + ".json")):
        return json.load(open(cand, encoding="utf-8"))
    return None

for tname, col in [("PassiveSkills", "Name"), ("Ascendancy", "Name"), ("Characters", "Name"),
                   ("BaseItemTypes", "Name"), ("ActiveSkills", "DisplayedName"), ("Words", "Text2"), ("WorldAreas", "Name")]:
    en, ko = table("English", tname), table("Korean", tname)
    if not en or not ko or len(en) != len(ko):
        report.append("table %s: missing or misaligned (%s/%s)" % (tname, en and len(en), ko and len(ko)))
        continue
    before = len(names)
    for e, k in zip(en, ko):
        add_name(e.get(col), k.get(col))
    report.append("table %s: %d rows, +%d names" % (tname, len(en), len(names) - before))

# ---------------------------------------------------------------- stat descriptions
PH = re.compile(r"\{(\d*)(?::[^}]*)?\}")

def strip_markup(s):
    s = re.sub(r"\[([^|\]]+)\|([^\]]+)\]", r"\2", s)
    s = re.sub(r"\[([^\]]+)\]", r"\1", s)
    s = s.replace("<", "").replace(">", "") if False else s
    return s

def en_key(line):
    order = []
    seq = [0]
    def rep(m):
        idx = int(m.group(1)) if m.group(1) != "" else seq[0]
        seq[0] = idx + 1
        order.append(idx)
        return "#"
    return PH.sub(rep, line), order

def ko_tpl(line, order):
    seq = [0]; bad = [False]
    def rep(m):
        idx = int(m.group(1)) if m.group(1) != "" else seq[0]
        seq[0] = idx + 1
        if idx not in order:
            bad[0] = True
            return "#"
        return "{#%d}" % (order.index(idx) + 1)
    res = PH.sub(rep, line)
    return None if bad[0] else res

def read_text(path):
    raw = open(path, "rb").read()
    if raw[:2] in (b"\xff\xfe", b"\xfe\xff"):
        return raw.decode("utf-16")
    try:
        return raw.decode("utf-16le")
    except UnicodeDecodeError:
        return raw.decode("utf-8", errors="ignore")

VAR = re.compile(r'^\s*([^"]*?)"((?:[^"\\]|\\.)*)"\s*(.*)$')

def parse_csd(text):
    """Yield (english_variants, korean_variants) per description block."""
    blocks = []
    cur = None; lang = None; expect_ids = False
    for raw in text.splitlines():
        line = raw.strip()
        if not line:
            continue
        if line.startswith("description") and not line.startswith("description_"):
            cur = {"English": []}; blocks.append(cur); lang = "English"; expect_ids = True
            continue
        if cur is None or line.startswith("include") or line.startswith("no_description"):
            continue
        if expect_ids:
            expect_ids = False
            continue
        m = re.match(r'lang "(.+)"', line)
        if m:
            lang = m.group(1); cur[lang] = []
            continue
        v = VAR.match(line)
        if v:
            cur.setdefault(lang, []).append(v.group(2))
    return blocks

templates = {}
files = sorted(glob.glob(os.path.join(src, "files", "*.csd")))
for path in files:
    blocks = parse_csd(read_text(path))
    added = 0
    for b in blocks:
        en, ko = b.get("English", []), b.get("Korean", [])
        if not ko or len(en) != len(ko):
            continue
        for e, k in zip(en, ko):
            e = strip_markup(e); k = strip_markup(k)
            el = e.split("\\n"); kl = k.split("\\n")
            if len(el) != len(kl):
                continue
            for e1, k1 in zip(el, kl):
                key, order = en_key(e1.strip())
                if not re.search(r"[A-Za-z]", key):
                    continue
                kt = ko_tpl(k1.strip(), order)
                if kt is None:
                    continue
                if "#" not in key:
                    add_name(key, kt)
                elif key not in templates:
                    templates[key] = kt
                    added += 1
    report.append("%s: %d blocks, +%d templates" % (os.path.basename(path), len(blocks), added))

os.makedirs(out, exist_ok=True)
patch = open(os.path.join(src, "patch.txt")).read().strip() if os.path.exists(os.path.join(src, "patch.txt")) else "?"
hdr = "-- Generated by tools/build_from_gamedata.py from the PoE2 client text (patch %s). Do not edit.\n" % patch
if names:
    with open(os.path.join(out, "ko_names_game.lua"), "w", encoding="utf-8") as f:
        f.write(hdr + "return {\n")
        for en in sorted(names):
            f.write("[%s]=%s,\n" % (lua_str(en), lua_str(names[en])))
        f.write("}\n")
if templates:
    with open(os.path.join(out, "ko_stats_game.lua"), "w", encoding="utf-8") as f:
        f.write(hdr + "-- '#' = number; '{#n}' = n-th number of the English line.\nreturn {\n")
        for e in sorted(templates):
            f.write("{%s,%s},\n" % (lua_str(e), lua_str(templates[e])))
        f.write("}\n")
ids_path = os.path.join(src, "ids", "passive_ids.json")
if os.path.exists(ids_path):
    ids = json.load(open(ids_path))
    with open(os.path.join(out, "passive_ids.lua"), "w", encoding="utf-8") as f:
        f.write(hdr + "-- passive id (build planner files) -> passive tree node id\nreturn {\n")
        for k in sorted(ids):
            f.write("[%s]=%d,\n" % (lua_str(k), ids[k]))
        f.write("}\n")
    report.append("passive ids: %d" % len(ids))
else:
    report.append("passive ids: MISSING")
report.append("TOTAL names=%d templates=%d patch=%s" % (len(names), len(templates), patch))
open(os.path.join(out, "gamedata_report.txt"), "w").write("\n".join(report) + "\n")
print("\n".join(report))
