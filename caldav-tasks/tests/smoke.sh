#!/usr/bin/env bash
# Real Noctalia + Umbriel + Radicale integration, in a disposable session.
# Run as: bash caldav-tasks/tests/smoke.sh
set -euo pipefail
umask 077
root="$(cd "$(dirname "$0")/.." && pwd)"
if [[ "${1:-}" != --isolated ]]; then
    command -v dbus-run-session >/dev/null
    temp="$(mktemp -d "${TMPDIR:-/tmp}/caldav-tasks-smoke.XXXXXXXX")"
    export HOME="$temp/home" XDG_CONFIG_HOME="$temp/config" XDG_DATA_HOME="$temp/data"
    export XDG_STATE_HOME="$temp/state" XDG_CACHE_HOME="$temp/cache" XDG_RUNTIME_DIR="$temp/run"
    mkdir -p "$HOME" "$XDG_RUNTIME_DIR"
    exec dbus-run-session -- bash "$0" --isolated "$temp"
fi
temp="$2"
[[ "${temp##*/}" == caldav-tasks-smoke.* && "$HOME" == "$temp/home" && "$XDG_RUNTIME_DIR" == "$temp/run" ]]
radicale_pid= compositor_pid= shell_pid=
cleanup() {
    local code=$?
    trap - EXIT
    for pid in "$shell_pid" "$compositor_pid" "$radicale_pid"; do
        if [[ -n "$pid" ]]; then kill "$pid" 2>/dev/null || true; fi
    done
    wait 2>/dev/null || true
    if [[ "$code" != 0 || "${KEEP_LOGS:-0}" == 1 ]]; then
        printf 'Test files and logs: %s\n' "$temp" >&2
    else
        rm -rf -- "$temp"
    fi
    exit "$code"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

export NOCTALIA_CONFIG_HOME="$XDG_CONFIG_HOME" NOCTALIA_STATE_HOME="$XDG_STATE_HOME"
export CALDAV_TASKS_TEST_DIR="$temp" LIBGL_ALWAYS_SOFTWARE=1
unset WAYLAND_DISPLAY WAYLAND_SOCKET DISPLAY UMBRIEL_SOCKET
mkdir -p "$XDG_CONFIG_HOME/noctalia" "$XDG_RUNTIME_DIR" "$temp/source"
port="${CALDAV_TEST_PORT:-$((30000 + RANDOM % 20000))}"
endpoint="http://127.0.0.1:$port/"
list="${endpoint}test/tasks/"
printf '%s\n' check-only > "$temp/password"
printf '%s\n' 'test:check-only' > "$temp/users"
cat > "$temp/radicale.ini" <<EOF
[server]
hosts = 127.0.0.1:$port
[auth]
type = htpasswd
htpasswd_filename = $temp/users
htpasswd_encryption = plain
[storage]
filesystem_folder = $temp/storage
EOF
radicale --config "$temp/radicale.ini" > "$temp/radicale.log" 2>&1 &
radicale_pid=$!

wait_for() {
    local name="$1"
    shift
    for ((i=0; i<100; i++)); do
        if "$@" >/dev/null 2>&1; then return 0; fi
        sleep 0.15
    done
    printf 'Timed out: %s\n' "$name" >&2
    return 1
}

curl_opts=(--silent --show-error --fail --user test:check-only --max-time 2)
wait_for Radicale curl "${curl_opts[@]}" -X PROPFIND -H 'Depth: 0' "$endpoint"
kill -0 "$radicale_pid"
curl "${curl_opts[@]}" -X MKCALENDAR -H 'Content-Type: application/xml' --data-binary \
    '<c:mkcalendar xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"><d:set><d:prop><d:displayname>Test Tasks</d:displayname><c:supported-calendar-component-set><c:comp name="VTODO"/></c:supported-calendar-component-set></d:prop></d:set></c:mkcalendar>' \
    "$list"
curl "${curl_opts[@]}" -X MKCALENDAR -H 'Content-Type: application/xml' --data-binary \
    '<c:mkcalendar xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"><d:set><d:prop><d:displayname>Events only</d:displayname><c:supported-calendar-component-set><c:comp name="VEVENT"/></c:supported-calendar-component-set></d:prop></d:set></c:mkcalendar>' \
    "${endpoint}test/events/"

sed -n '/^id = "blockedste899\/caldav-tasks"/,$p' "$root/../catalog.toml" > "$temp/catalog-entry"
{ printf '%s\n' '[[plugin]]'; cat "$temp/catalog-entry"; } > "$temp/source/catalog.toml"
mkdir "$temp/source/caldav-tasks"
cp -r "$root"/{lib,translations,*.luau,plugin.toml} "$temp/source/caldav-tasks/"
cat >> "$temp/source/caldav-tasks/panel.luau" <<'EOF'

function onIpc(kind)
  if kind == "probe-editor" then
    startEditor(nil)
  elseif not opened or kind ~= ("probe-" .. tab) then
    return
  end
  noctalia.writeFile(noctalia.getenv("CALDAV_TASKS_TEST_DIR") .. "/" .. kind, "ok")
end
EOF
cat >> "$temp/source/caldav-tasks/plugin.toml" <<'EOF'

[[service]]
id = "probe"
entry = "probe.luau"
EOF
cat > "$temp/source/caldav-tasks/probe.luau" <<'EOF'
local shared = require("./lib/shared.luau")
local dir = noctalia.getenv("CALDAV_TASKS_TEST_DIR")
local function save(key, value)
  local path = dir .. "/" .. key .. ".json"
  noctalia.writeFile(path .. ".tmp", noctalia.json.encode(value or {}))
  noctalia.renameFile(path .. ".tmp", path)
end
for _, key in ipairs({ shared.status, shared.snapshot, shared.result }) do
  save(key, noctalia.state.get(key))
  noctalia.state.watch(key, function(value) save(key, value) end)
end
function onIpc(kind, payload)
  if kind == "send" then
    noctalia.state.set(shared.command, assert(noctalia.json.decode(payload)))
  end
end
EOF
cat > "$XDG_CONFIG_HOME/noctalia/config.toml" <<EOF
[plugins]
enabled = ["blockedste899/caldav-tasks"]
auto_update = "none"
[[plugins.source]]
name = "smoke"
kind = "path"
location = "$temp/source"
enabled = true

[plugin_settings."blockedste899/caldav-tasks"]
server_url = "$endpoint"
username = "test"
password_file = "$temp/password"
show_events = false

[bar.default]
start = ["test-tasks"]
center = []
end = []
[widget.test-tasks]
type = "blockedste899/caldav-tasks:tasks"

[shell.animation]
enabled = false
EOF
cat > "$temp/umbriel.toml" <<'EOF'
[general]
xwayland = false
autostart = []
show_cheatsheet = false
EOF
WLR_BACKENDS=headless WLR_HEADLESS_OUTPUTS=1 WLR_RENDERER=pixman \
    umbriel -c "$temp/umbriel.toml" > "$temp/umbriel.log" 2>&1 &
compositor_pid=$!
display_ready() { compgen -G "$XDG_RUNTIME_DIR/wayland-*" | grep -v '\.lock$'; }
wait_for 'Umbriel socket' display_ready
export WAYLAND_DISPLAY="$(basename "$(display_ready | head -n 1)")"

start_shell() {
    noctalia > "$temp/noctalia.log" 2>&1 &
    shell_pid=$!
    wait_for 'Noctalia IPC' noctalia msg status
    kill -0 "$shell_pid"
}
start_shell

status="$temp/caldav_tasks.status.json"
snapshot="$temp/caldav_tasks.snapshot.json"
result="$temp/caldav_tasks.result.json"
ready() { jq -e '.phase == "ready"' "$status"; }
send() { noctalia msg plugin blockedste899/caldav-tasks:probe all send "$1" >/dev/null; }
success() { jq -e --arg token "$1" '.token == $token and .ok == true' "$result"; }
wait_for 'discovered VTODO list' ready
jq -e '.name == "Test Tasks" and .writable == true and (.choices | length) == 1' "$status" >/dev/null

day1="$(date +%F)"
day2="$(date -d tomorrow +%F)"
create() {
    send "$(jq -cn --arg date "$day1" '{kind:"create",token:"create",date:$date,title:"Тест & coffee",freq:"DAILY"}')"
}
create
wait_for 'task creation' success create
wait_for 'refresh after create' ready
url="$(jq -er '.tasks[0].id' "$snapshot")"
etag="$(jq -er '.tasks[0].etag' "$snapshot")"
rid="$(jq -er '.tasks[0].base.start' "$snapshot")"
send "$(jq -cn --arg u "$url" --arg e "$etag" --argjson r "$rid" '{kind:"toggle",token:"toggle",id:$u,etag:$e,rid:$r,done:true}')"
wait_for 'habit completion' success toggle
wait_for 'refresh after completion' ready
jq -e '.tasks[0].base.done == false and .tasks[0].overrides[0].done == true and (.tasks[0].overrides | length) == 1' "$snapshot" >/dev/null

noctalia msg panel-open blockedste899/caldav-tasks:agenda agenda >/dev/null
panel_probe() {
    noctalia msg plugin blockedste899/caldav-tasks:agenda all "probe-$1" >/dev/null
    test -s "$temp/probe-$1"
}
wait_for 'agenda UI' panel_probe agenda
umbriel settle >/dev/null
capture() {
    if [[ "${CAPTURE:-0}" == 1 ]]; then
        noctalia msg screenshot-fullscreen --save-to-file --no-copy-to-clipboard --no-annotate \
            --directory "$temp" --filename-pattern "$1" --no-append-mode-suffix >/dev/null
        wait_for "$1 screenshot" test -s "$temp/$1.png"
        noctalia msg notification-clear-active >/dev/null
    fi
}
capture agenda
wait_for 'editor UI' panel_probe editor
umbriel settle >/dev/null
capture editor
noctalia msg panel-close blockedste899/caldav-tasks:agenda >/dev/null
noctalia msg panel-open blockedste899/caldav-tasks:agenda stats >/dev/null
wait_for 'statistics UI' panel_probe stats
umbriel settle >/dev/null
capture stats
noctalia msg panel-close blockedste899/caldav-tasks:agenda >/dev/null

# An out-of-band client changes the resource without the plugin polling yet.
etag="$(jq -er '.tasks[0].etag' "$snapshot")"
curl "${curl_opts[@]}" "$url" | sed "s/^SUMMARY:.*/SUMMARY:External edit\\r/" > "$temp/remote.ics"
curl "${curl_opts[@]}" -X PUT -H 'Content-Type: text/calendar' -H "If-Match: $etag" --data-binary "@$temp/remote.ics" "$url"
send "$(jq -cn --arg u "$url" --arg e "$etag" --argjson r "$rid" '{kind:"toggle",token:"conflict",id:$u,etag:$e,rid:$r,done:false}')"
conflicted() { jq -e '.token == "conflict" and .ok == false and .code == 412' "$result"; }
wait_for 'conflict protected by the server' conflicted
wait_for 'refresh after conflict' ready
jq -e '.tasks[0].base.title == "External edit" and .tasks[0].overrides[0].done == true' "$snapshot" >/dev/null

etag="$(jq -er '.tasks[0].etag' "$snapshot")"
send "$(jq -cn --arg u "$url" --arg e "$etag" --argjson r "$((rid + 1))" --arg date "$day2" \
    '{kind:"edit",token:"split",scope:"future",id:$u,etag:$e,rid:$r,date:$date,title:"New habit",freq:"WEEKLY",weekdays:[true,true,true,true,true,true,true]}')"
wait_for 'schedule split' success split
wait_for 'refresh after split' ready
jq -e '[.tasks[].group] | length == 2 and (unique | length) == 1' "$snapshot" >/dev/null
jq -e '[.tasks[].overrides[] | select(.done)] | length == 1' "$snapshot" >/dev/null

cp "$temp/noctalia.log" "$temp/noctalia.first.log"
kill "$shell_pid"
wait "$shell_pid" || true
shell_pid=
rm -- "$status" "$snapshot"
start_shell
wait_for 'sync after a Noctalia restart' ready
jq -e '(.tasks | length) == 2 and ([.tasks[].overrides[] | select(.done)] | length) == 1' "$snapshot" >/dev/null

if grep -Ei 'caldav-tasks.*(chunk error|runtime error|budget exceeded|unknown prop|invalid prop|unexpectedly)' "$temp"/noctalia*.log; then
    exit 1
fi
printf '%s\n' 'Noctalia/Radicale smoke test passed: discovery, task creation, completion, panels, conflict, schedule change, restart.'
