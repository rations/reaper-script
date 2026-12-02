#!/bin/sh
# Copy the script to REAPER's Scripts folder on a Mac, over ssh.
# The ssh host (as in your ~/.ssh/config) is the first argument, else $THROWEDITOR_DEPLOY_HOST, else the first line of
# tools/deploy-host.local (not committed).
set -e
here=$(cd "$(dirname "$0")/.." && pwd)
host=${1:-$THROWEDITOR_DEPLOY_HOST}
if [ -z "$host" ] && [ -f "$here/tools/deploy-host.local" ]; then host=$(head -n 1 "$here/tools/deploy-host.local"); fi
if [ -z "$host" ]; then
  echo "usage: tools/deploy_mac.sh HOST   (or set THROWEDITOR_DEPLOY_HOST, or put the host in tools/deploy-host.local)" >&2
  exit 2
fi
dest='Library/Application Support/REAPER/Scripts/ThrowEditor'
ssh "$host" "mkdir -p \"\$HOME/$dest/lib\""
scp -q "$here/ThrowEditor.lua" "$host:$dest/"
scp -q "$here"/lib/*.lua "$here/lib/json.LICENSE" "$host:$dest/lib/"
ssh "$host" "ls -l \"\$HOME/$dest\" \"\$HOME/$dest/lib\""
