# VocalFX Throws (REAPER script)

Send-effect "throws" on words: select words (or a time range), shape the throw in the throw editor (waveform,
handles, fade shapes, points) and it is written on a send's volume envelope to an FX-return track; **Remove**
clears it.

- `VocalFX.lua`: the action to load in REAPER (Actions → New action → Load ReaScript…)
- `lib/`: modules (platform, config, audio export, whisper transcription, words, sends, UI) + vendored rxi/json
- `tools/apidoc.py NAME…`: REAPER API signature from the locally generated docs (reference)
- `tools/imguidoc.py NAME…`: same for ReaImGui
- `tools/check_api.py`: checks every `reaper.*` / `ImGui.*` name used against the Mac 7.61, Linux 7.59 and
  online 7.86 docs, and the ReaImGui 0.10.0.5 doc
- `tools/deploy_mac.sh`: copy the script to the Mac's REAPER Scripts folder
- `tests/test_words.lua`: offline test (plain Lua 5.3/5.4) of whisper parsing + loudness refinement

Requirements: REAPER 5.95+, ReaImGui 0.10+, whisper-cli + ggml model in `<resource path>/Data/VocalFX/`.
