# Sourced by the test scripts. They quit the installed copy before backing up preferences, and a
# clean quit clears its saved focus session ("turned off"), so they carry the session over by hand.
# Without its "restored at" stamp: a stamp less than a minute old would read as a crash loop when the
# copy is relaunched, and it would come back off.

# Prints the saved session (base64, for `plutil -replace focusSession -data`), or nothing.
session_carry() {
  local j; j=$(mktemp)
  if defaults export com.pixelfocus.app - 2>/dev/null | plutil -extract focusSession raw -o - - 2>/dev/null \
       | base64 -d >"$j" 2>/dev/null && [[ -s "$j" ]]; then
    plutil -remove restoredAt "$j" >/dev/null 2>&1 || true
    base64 <"$j" | tr -d '\n'
  fi
  rm -f "$j"
  return 0
}
