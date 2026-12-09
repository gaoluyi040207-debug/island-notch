#!/bin/bash
# Debug: save a rendering of the island's current state to $1 (default ./build/snapshot.png).
OUT="${1:-build/snapshot.png}"
rm -f "$HOME/.island-replica/snapshot.png"
notifyutil -p local.island.snapshot
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -f "$HOME/.island-replica/snapshot.png" ] && break; sleep 0.2; done
cp "$HOME/.island-replica/snapshot.png" "$OUT" && echo "$OUT"
