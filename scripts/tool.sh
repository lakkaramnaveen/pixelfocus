# Sourced by the on-screen tests. tool <name> <out>: compiles scripts/<name>.swift to <out>, reusing
# a cached build while the source and compiler are unchanged (compiling costs 0.6–1.2 s each).
tool() {
  local src="scripts/$1.swift" out="$2" dir="${XDG_CACHE_HOME:-$HOME/Library/Caches}/PixelFocusTests"
  local key; key=$( { shasum -a 256 "$src"; swiftc --version 2>&1; } | shasum -a 256 | cut -c1-16)
  mkdir -p "$dir"
  if [[ ! -x "$dir/$1-$key" ]]; then
    swiftc -O -o "$dir/$1-$key.tmp" "$src" 2>/dev/null && mv "$dir/$1-$key.tmp" "$dir/$1-$key" || return 1
    find "$dir" -name "$1-*" ! -name "$1-$key" -delete 2>/dev/null   # older builds of it
  fi
  cp "$dir/$1-$key" "$out"
}

# textedit_fresh: TextEdit started with no documents but the ones a test makes. macOS reopens
# the windows it had when it last quit (each test quits it), and those old untitled documents
# sat behind or beside the test's own, where PixelFocus rightly lit them too (seen: a document
# restored at the test window's earlier place, lit with it after the displays changed).
# -ApplePersistenceIgnoreState skips the restoring for this launch only; your settings stay.
textedit_fresh() {
  open -g -a TextEdit --args -ApplePersistenceIgnoreState YES
  for _ in $(seq 1 30); do pgrep -x TextEdit >/dev/null && break; sleep 0.1; done
  sleep 0.5
  osascript -e 'tell application "TextEdit" to close every document saving no' >/dev/null 2>&1
  # With no documents, TextEdit opens its Open panel (iCloud): a panel of the front app, which
  # PixelFocus rightly lights with the document. Cancelled.
  for _ in 1 2 3 4 5; do
    local n; n=$(osascript -e 'tell application "System Events" to tell process "TextEdit" to count (windows whose name is "Open" or subrole is "AXDialog")' 2>/dev/null || echo 0)
    (( n > 0 )) || break
    osascript -e 'tell application "TextEdit" to activate' -e 'tell application "System Events" to key code 53' >/dev/null 2>&1; sleep 0.3
  done
}
