#!/bin/sh
# Copy the script to the Mac's REAPER Scripts folder (ssh host ""$HOST"").
set -e
here=$(cd "$(dirname "$0")/.." && pwd)
dest='Library/Application Support/REAPER/Scripts/VocalFX'
ssh "$HOST" "mkdir -p \"\$HOME/$dest/lib\""
scp -q "$here/VocalFX.lua" ""$HOST":$dest/"
scp -q "$here"/lib/*.lua "$here/lib/json.LICENSE" ""$HOST":$dest/lib/"
ssh "$HOST" "ls -l \"\$HOME/$dest\" \"\$HOME/$dest/lib\""
