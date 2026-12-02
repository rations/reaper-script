#!/usr/bin/env python3
"""Print the Lua signature, description and minimum version of ReaImGui functions/constants.
Usage: python3 -I tools/imguidoc.py Name [Name...]   (names without the ImGui. prefix)"""
import html, os, re, sys

# Reference docs folder: $THROWEDITOR_REF, else reference/ in the repo (not committed; e.g. a link to wherever the
# docs are kept). It holds reascript/reascripthelp-*.html (REAPER: Help > ReaScript documentation, saved per
# REAPER version) and reaimgui/release/reaper_imgui_doc.html (ReaImGui: its "ReaImGui documentation" action).
REF = os.environ.get("THROWEDITOR_REF") or os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "reference")
doc = os.path.join(REF, "reaimgui", "release", "reaper_imgui_doc.html")
t = open(doc, encoding="utf-8").read()
for name in sys.argv[1:]:
    m = re.search(r'<details id="%s"><summary>([^<]*)</summary>(.*?)</details>' % re.escape(name), t, re.S)
    if not m:
        print("== %s: NOT FOUND\n" % name)
        continue
    body = m.group(2)
    lua = re.search(r"<th>Lua</th><td><code>(.*?)</code>", body, re.S)
    lua = html.unescape(re.sub(r"<[^>]+>", "", lua.group(1))) if lua else "(no Lua)"
    desc = " ".join(html.unescape(re.sub(r"<[^>]+>", " ", body.split("</table>", 1)[-1])).split())
    print("== %s [%s]\n  %s\n  %s\n" % (name, m.group(1), lua, desc[:600]))
