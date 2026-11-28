#!/usr/bin/env zsh
# Open remote machines at http://<name>.localhost (no port number), per routes.local
# (not tracked by git; see routes.local.example).
#   - localhost-proxy (this directory) runs as a LaunchAgent on 127.0.0.1 / ::1 port 8780,
#     and routes by host name to 127.0.0.1:<port> (usually an SSH LocalForward).
#   - pf redirects loopback port 80 to 8780 (a LaunchDaemon reloads the rule at boot),
#     because only root can listen on port 80. Only loopback (lo0) is affected.
# Note: anything else you run on localhost:80 on this Mac becomes unreachable.
#
# Usage:
#   install.sh               install or update (asks for sudo)
#   install.sh --uninstall   remove everything
set -e -u -o pipefail

NAME=localhost-proxy
LABEL=io.github.siroshun09.${NAME}
PORT=8780
SRC_DIR=${0:A:h}
BIN=$HOME/.local/bin/$NAME
AGENT_PLIST=$HOME/Library/LaunchAgents/${LABEL}.plist
LOG=$HOME/Library/Logs/${NAME}.log
PF_ANCHOR=com.apple/${NAME}
PF_RULES=/etc/pf.anchors/${NAME}
PF_PLIST=/Library/LaunchDaemons/${LABEL}.pf.plist

if [[ ${1:-} == --uninstall ]]; then
  launchctl bootout "gui/$UID/${LABEL}" 2>/dev/null || true
  sudo launchctl bootout "system/${LABEL}.pf" 2>/dev/null || true
  sudo pfctl -a "$PF_ANCHOR" -F all 2>/dev/null || true
  sudo rm -f "$PF_PLIST" "$PF_RULES"
  rm -f "$AGENT_PLIST" "$BIN"
  echo "Uninstalled."
  exit 0
fi

# plist <label> <extra keys> <args...>: prints a launchd plist that runs <args> at load
plist() {
  local label=$1 extra=$2 a; shift 2
  print -r -- '<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>'"$label"'</string>
  <key>ProgramArguments</key>
  <array>'
  for a in "$@"; do print -r -- "    <string>$a</string>"; done
  print -r -- '  </array>
  <key>RunAtLoad</key>
  <true/>'"$extra"'
</dict>
</plist>'
}

# reload [sudo] <domain> <plist>: (re)loads a launchd job. bootout finishes
# asynchronously, so bootstrap is retried until the old job is gone
reload() {
  local run=() i
  [[ $1 == sudo ]] && { run=(sudo); shift; }
  $run launchctl bootout "$1/$(/usr/libexec/PlistBuddy -c 'Print :Label' "$2")" 2>/dev/null || true
  for i in {1..10}; do
    $run launchctl bootstrap "$1" "$2" 2>/dev/null && return
    sleep 1
  done
  $run launchctl bootstrap "$1" "$2"
}

ROUTES=$SRC_DIR/routes.local
[[ -f $ROUTES ]] || { echo "Create $ROUTES first (see routes.local.example)." >&2; exit 1; }

# 1. Build the proxy (Go from install-go.sh)
go=$HOME/.local/go/bin/go
[[ -x $go ]] || { echo "Go not found at $go. Run install-go.sh first." >&2; exit 1; }
mkdir -p "${BIN:h}"
# Build to a new file and rename it: macOS kills a binary overwritten in place
(cd "$SRC_DIR" && CGO_ENABLED=0 GOTOOLCHAIN=local "$go" build -trimpath -o "$BIN.new" .)
mv -f "$BIN.new" "$BIN"

# 2. Run it as a LaunchAgent, with the routes from routes.local
args=("$BIN" -port "$PORT")
while read -r name port _; do
  [[ -z $name || $name == \#* ]] && continue
  args+=(-route "${name}=${port}")
done < "$ROUTES"
mkdir -p "${AGENT_PLIST:h}" "${LOG:h}"
plist "$LABEL" "
  <key>KeepAlive</key>
  <true/>
  <key>StandardErrorPath</key>
  <string>$LOG</string>" "${args[@]}" > "$AGENT_PLIST"
reload "gui/$UID" "$AGENT_PLIST"

# 3. Redirect loopback port 80 to the proxy (pf). -E enables pf, which is off by default
print -r -- "# ${NAME} (dotfiles): loopback port 80 -> ${PORT}
rdr pass on lo0 inet proto tcp from any to 127.0.0.1 port 80 -> 127.0.0.1 port ${PORT}
rdr pass on lo0 inet6 proto tcp from any to ::1 port 80 -> ::1 port ${PORT}" | sudo tee "$PF_RULES" > /dev/null
plist "${LABEL}.pf" "" /sbin/pfctl -E -a "$PF_ANCHOR" -f "$PF_RULES" | sudo tee "$PF_PLIST" > /dev/null
sudo chmod 644 "$PF_RULES" "$PF_PLIST"
reload sudo system "$PF_PLIST"

# Wait until port 80 reaches the proxy (any HTTP response will do). Not the proxy
# port directly: those connections can stall while pf redirects port 80
for _ in {1..10}; do
  if curl -s -o /dev/null --max-time 2 http://127.0.0.1/; then
    echo "Installed. Open http://<name>.localhost for each route in routes.local."
    exit 0
  fi
  sleep 1
done
echo "Failed to start. See $LOG and: sudo pfctl -a $PF_ANCHOR -s nat" >&2
exit 1
