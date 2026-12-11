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
