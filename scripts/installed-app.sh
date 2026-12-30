# Sourced by build.sh and uninstall.sh.
DEST="$HOME/Applications/Moorenest.app"

check_app() {
  [[ -e "$DEST" || -L "$DEST" ]] || return 0
  local id
  id=$(plutil -extract CFBundleIdentifier raw -o - "$DEST/Contents/Info.plist" 2>/dev/null) || id=
  if [[ -L "$DEST" || "$id" != com.pislop.moorenest ]]; then
    echo "Refusing to change $DEST. Expected a com.pislop.moorenest app bundle." >&2
    exit 1
  fi
}

# comm excludes arguments, which could themselves contain the app path.
app_pids() {
  ps -ww -U "$UID" -o pid=,comm= | APP_PATH="$DEST/" awk '
    { pid = $1; sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "") }
    index($0, ENVIRON["APP_PATH"]) == 1 { print pid }'
}

stop_app() {
  local pids
  check_app
  START=no
  if [[ ! -d "$DEST" ]]; then START=first; return 0; fi
  pids=$(app_pids)
  [[ -n "$pids" ]] || return 0
  START=running
  kill $pids 2>/dev/null || true
  for _ in {1..50}; do
    sleep 0.2
    pids=$(app_pids)
    if [[ -z "$pids" ]]; then check_app; return 0; fi
  done
  echo "$DEST is still running. Quit it and try again." >&2
  exit 1
}
