#!/usr/bin/env bash
# Builds the trailer from nothing: build/twts_trailer_discord.mp4 and build/twts_trailer_1080p.mp4.
set -euo pipefail
cd "$(dirname "$0")"
WIDGET=${WIDGET:-../../BAR-Widgets/Widgets/community/gui_time_weighted_team_stats}
mkdir -p build
node metrics.mjs                                                         # glyph widths of BAR's fonts
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tts.ps1 > /dev/null   # the narrator's lines
lua director.lua "$WIDGET" build                                         # the widget's shots
node audio.mjs                                                           # music, narrator, effects
node render.mjs --workers 4                                              # every frame, from Chrome
bash encode.sh                                                           # the two mp4 files
