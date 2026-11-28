#!/bin/sh
# Renders the first page/slide/sheet thumbnail of <file> with macOS Quick Look.
#   tool/fidelity/quicklook.sh <file> <out.png> [size=1600] [timeout_s=25]
# Exits 0 and writes <out.png> on success; exits 1 when Quick Look cannot
# render the file (it hangs on some formats, so the call is time-boxed).
set -u
file="$1"; out="$2"; size="${3:-1600}"; limit="${4:-25}"
tmp="$(mktemp -d)"
qlmanage -t -s "$size" -o "$tmp" "$file" >/dev/null 2>&1 &
pid=$!
n=0
while kill -0 "$pid" 2>/dev/null && [ "$n" -lt "$limit" ]; do
  sleep 1; n=$((n + 1))
done
kill "$pid" 2>/dev/null
produced="$tmp/$(basename "$file").png"
if [ -f "$produced" ]; then
  mv "$produced" "$out"; rm -rf "$tmp"; exit 0
fi
rm -rf "$tmp"; exit 1
