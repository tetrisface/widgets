#!/usr/bin/env bash
# Contact sheet from a video at given seconds: grab.sh <video> <out.png> <columns> <tile width> t1 t2 ...
video=$1; out=$2; cols=$3; width=$4; shift 4
tmp=$(dirname "$0")/build/grab; rm -rf "$tmp"; mkdir -p "$tmp"; i=0
for t in "$@"; do ffmpeg -hide_banner -loglevel error -y -ss "$t" -i "$video" -frames:v 1 "$tmp/f_$i.png"; i=$((i+1)); done
rows=$(( (i + cols - 1) / cols ))
ffmpeg -hide_banner -loglevel error -y -i "$tmp/f_%d.png" -vf "scale=$width:-1,tile=${cols}x${rows}" -frames:v 1 "$out"
