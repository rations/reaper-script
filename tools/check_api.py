#!/usr/bin/env python3
"""Check every reaper.* and ImGui.* name used by the script against the locally generated docs.

For each REAPER function: is it in the macOS doc (7.61), the Linux doc (7.59) and the online doc (7.86)?
For each ImGui name: is it in the ReaImGui 0.10.0.5 doc, and since which ReaImGui version?
Exit code 1 if anything is missing from the Mac doc or the ReaImGui doc.
Usage: python3 -I tools/check_api.py [files...]   (default: ThrowEditor.lua lib/*.lua)"""
import glob, html, os, re, sys

# Reference docs folder: $THROWEDITOR_REF, else reference/ in the repo (not committed; e.g. a link to wherever the
# docs are kept). It holds reascript/reascripthelp-*.html (REAPER: Help > ReaScript documentation, saved per
# REAPER version) and reaimgui/release/reaper_imgui_doc.html (ReaImGui: its "ReaImGui documentation" action).
REF = os.environ.get("THROWEDITOR_REF") or os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "reference")
DOCS = {
    "mac7.61": REF + "/reascript/reascripthelp-7.61-mac.html",
    "linux7.59": REF + "/reascript/reascripthelp-7.59-linux.html",
    "online7.86": REF + "/reascript/reascripthelp-online-7.86.html",
}
IMGUI = REF + "/reaimgui/release/reaper_imgui_doc.html"
# Lua built-ins documented in the "ReaScript/Lua Built-In Function list" (not API functions).
BUILTINS = {"defer", "runloop", "atexit", "set_action_options", "get_action_context", "new_array", "gmem_attach",
            "gmem_read", "gmem_write", "time_precise"}
# Names of the form reaper.ImGui_* are provided by ReaImGui itself.
LIB_OK = {"ImGui_GetBuiltinPath"}

here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
files = sys.argv[1:] or [os.path.join(here, "ThrowEditor.lua")] + sorted(glob.glob(os.path.join(here, "lib", "*.lua")))
files = [f for f in files if not f.endswith("json.lua")]

def names_in(path):
    t = open(path, encoding="utf-8", errors="replace").read()
    return set(re.findall(r'<a name="([A-Za-z_][A-Za-z0-9_]*)"><hr></a>', t)), t

docs = {k: names_in(v) for k, v in DOCS.items() if os.path.exists(v)}
imgui_doc = open(IMGUI, encoding="utf-8").read()

used_reaper, used_imgui = {}, {}
for f in files:
    src = open(f, encoding="utf-8").read()
    # strip comments
    src_nc = re.sub(r"--\[\[.*?\]\]", "", src, flags=re.S)
    src_nc = re.sub(r"--[^\n]*", "", src_nc)
    for m in re.finditer(r"\breaper\.([A-Za-z_][A-Za-z0-9_]*)", src_nc):
        used_reaper.setdefault(m.group(1), set()).add(os.path.relpath(f, here))
    for m in re.finditer(r"\bImGui\.([A-Za-z_][A-Za-z0-9_]*)", src_nc):
        used_imgui.setdefault(m.group(1), set()).add(os.path.relpath(f, here))

bad = 0
print("REAPER API (%d names)" % len(used_reaper))
print("  %-32s %s" % ("name", "  ".join(docs.keys())))
for n in sorted(used_reaper):
    if n in BUILTINS:
        # built-ins are listed in the doc text, not as <a name=...> anchors
        found = {k: ("reaper." + n) in t or (n + "(") in t for k, (_, t) in docs.items()}
    elif n in LIB_OK:
        found = {k: True for k in docs}
    else:
        found = {k: n in s for k, (s, _) in docs.items()}
    flag = "" if found.get("mac7.61") else "   <-- MISSING ON MAC"
    if not found.get("mac7.61"):
        bad += 1
    print("  %-32s %s%s" % (n, "  ".join(("yes" if found[k] else "NO ").ljust(len(k)) for k in docs), flag))

print("\nReaImGui (%d names)" % len(used_imgui))
for n in sorted(used_imgui):
    m = re.search(r'<details id="%s"><summary>([^<]*)</summary>(.*?)</details>' % re.escape(n), imgui_doc, re.S)
    if not m:
        bad += 1
        print("  %-36s NOT FOUND   <--" % n)
        continue
    since = re.search(r"&middot; (v[0-9.]+\+)", m.group(2))
    print("  %-36s %-10s %s" % (n, since.group(1) if since else "?", m.group(1).split(":")[0]))

print("\n%s" % ("ALL FOUND" if bad == 0 else "%d MISSING" % bad))
sys.exit(1 if bad else 0)
