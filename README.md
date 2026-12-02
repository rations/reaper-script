# Throw Editor (REAPER script)

Send-effect "throws" on words: select words (or a time range), shape the throw in the throw editor (waveform,
handles, fade shapes, points) and it is written on a send's volume envelope to an FX-return track; **Remove**
clears it.

- `ThrowEditor.lua`: the action to load in REAPER (Actions → New action → Load ReaScript…)
- `lib/`: modules (platform, config, audio export, whisper transcription, words, sends, UI) + vendored rxi/json
- `tools/apidoc.py NAME…`: REAPER API signature from locally saved docs (the reference docs folder, below)
- `tools/imguidoc.py NAME…`: same for ReaImGui
- `tools/check_api.py`: checks every `reaper.*` / `ImGui.*` name used against the Mac 7.61, Linux 7.59 and
  online 7.86 docs, and the ReaImGui 0.10.0.5 doc
- `tools/deploy_mac.sh HOST`: copy the script to REAPER's Scripts folder on a Mac over ssh (HOST as in your
  `~/.ssh/config`; or set `THROWEDITOR_DEPLOY_HOST`, or put it in `tools/deploy-host.local`, which is not committed)
- `tests/test_words.lua`: offline test (plain Lua 5.3/5.4) of whisper parsing + loudness refinement

Reference docs folder for the tools: `$THROWEDITOR_REF`, else `reference/` in the repo (not committed; can be a
link). It holds `reascript/reascripthelp-7.61-mac.html`, `-7.59-linux.html`, `-online-7.86.html` (REAPER: Help →
ReaScript documentation, saved per version) and `reaimgui/release/reaper_imgui_doc.html` (ReaImGui's documentation).

Requirements: REAPER 5.95+, ReaImGui 0.10+, whisper-cli + ggml model in `<resource path>/Data/ThrowEditor/`.
