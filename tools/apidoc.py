#!/usr/bin/env python3
"""Print the Lua signature + description of REAPER API functions from locally generated docs.
Usage: python3 -I tools/apidoc.py [--doc PATH] Name [Name...]
Default doc: reascript/reascripthelp-7.61-mac.html in the reference docs folder (see below)."""
import html, os, re, sys

# Reference docs folder: $THROWEDITOR_REF, else reference/ in the repo (not committed; e.g. a link to wherever the
# docs are kept). It holds reascript/reascripthelp-*.html (REAPER: Help > ReaScript documentation, saved per
# REAPER version) and reaimgui/release/reaper_imgui_doc.html (ReaImGui: its "ReaImGui documentation" action).
REF = os.environ.get("THROWEDITOR_REF") or os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "reference")

args = sys.argv[1:]
doc = os.path.join(REF, "reascript", "reascripthelp-7.61-mac.html")
if args[:1] == ["--doc"]:
    doc, args = args[1], args[2:]
text = open(doc, encoding="utf-8", errors="replace").read()
for name in args:
    m = re.search(r'<a name="%s"><hr></a>' % re.escape(name), text)
    if not m:
        print("== %s: NOT IN %s\n" % (name, os.path.basename(doc)))
        continue
    nxt = re.search(r'<a name="[^"]+"><hr></a>', text[m.end():])
    sec = text[m.end(): m.end() + (nxt.start() if nxt else 6000)]
    lua = re.search(r'<div class="l_func">(.*?)</div>', sec, re.S)
    lua = html.unescape(re.sub(r"<[^>]+>", "", lua.group(1))).replace("Lua: ", "").strip() if lua else "(no Lua binding)"
    body = re.sub(r'<div class="[cepl]_func">.*?</div>', "", sec, flags=re.S)
    body = " ".join(html.unescape(re.sub(r"<[^>]+>", " ", body)).split())
    print("== %s\n  %s\n  %s\n" % (name, lua, body))
