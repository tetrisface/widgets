# Time Weighted Team Stats: launch trailer

A 67 second trailer built from code: `bash build.sh` writes `build/twts_trailer_discord.mp4`
(720p, under Discord's 10 MB limit) and `build/twts_trailer_1080p.mp4`.

```mermaid
flowchart LR
  W[widget source] --> D[director.lua<br>mock Spring + gl, scripted 8v8 game]
  D -->|shots/*.jsonl| R[render.mjs<br>headless Chrome, one screenshot a frame]
  T[timeline.mjs<br>scenes, cues, narrator] --> A[audio.mjs<br>synth, narrator, effects]
  T --> P[trailer.html/js/css<br>renderAt t]
  P --> R
  R -->|picture.mkv| E[encode.sh]
  A -->|audio.wav| E
```

- `director.lua` + `shots.lua`: the real widget runs against a mock engine; every `DrawScreen` is
  recorded as primitives. `replay.js` draws a recorded frame on a WebGL canvas.
- `timeline.mjs`: the one clock. Scene bounds, the narrator's lines and the shared cues; the
  picture and the sound both read it, so edits stay in sync.
- `trailer.js`: `renderAt(t)` places everything for time `t`; nothing animates on its own, so
  frames render in any order and in parallel.
- `audio.mjs`: an original track at 120 BPM, the narrator (`tts.ps1`, a Windows SAPI voice) and
  effects. It prints how far each line stands above the music; keep those above about +3 dB.

Needs Node 22+, Lua 5.4, ffmpeg, Chrome and the BAR checkout for its fonts (paths in `cdp.mjs`).

Iterating: `node render.mjs --stills 16.1,30.9` then `bash sheet.sh sheet.png` for stills;
`bash grab.sh build/twts_trailer_discord.mp4 out.png 3 640 16.1 30.9` for frames of the result.
