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
# Inject only into the disposable copy, not the installed plugin.
sed -i 's/key = tab, revealKey = reveal/key = tab, onScroll = "onProbeScroll", scrollToBottomRev = scrollProbeRev, revealKey = reveal/' \
    "$temp/source/caldav-tasks/panel.luau"
if [[ -n "${CALDAV_TEST_PANEL_HEIGHT:-}" ]]; then
    [[ "$CALDAV_TEST_PANEL_HEIGHT" =~ ^[1-9][0-9]{2,3}$ ]]
    sed -i -e "s/^height = \"content\"$/height = $CALDAV_TEST_PANEL_HEIGHT/" -e '/^max_height = /d' \
        "$temp/source/caldav-tasks/plugin.toml"
fi
cat >> "$temp/source/caldav-tasks/panel.luau" <<'EOF'

-- Record the actual extent, after the host applies the deferred scroll.
function onProbeScroll(offset, maximum)
  noctalia.writeFile(noctalia.getenv("CALDAV_TASKS_TEST_DIR") .. "/ui-scroll.json",
    noctalia.json.encode({ offset = tonumber(offset), maximum = tonumber(maximum) }))
end

local originalMonthScroll = onCalendarScroll
function onCalendarScroll(offset, maximum)
  wheel.lastOffset, wheel.maximum = tonumber(offset), tonumber(maximum)
  originalMonthScroll(offset, maximum)
end

function onIpc(kind, payload)
  if kind == "probe-editor" then
    startEditor(nil)
    local form = editForm()
    local footer = form.children[#form.children]
    assert(footer.props.key == "date-save")
    assert(footer.children[2].type == "input" and footer.children[2].props.key == "date:" .. editor.id)
    assert(footer.children[3].type == "button" and footer.children[3].props.text == tr("action.save"))
    assert(form.children[3].props.text == tr("edit.repeat"))
  elseif kind == "probe-next-month" then
    changeMonth(1)
  elseif kind == "probe-old-result" then
    pending = { token = "old-view-save", kind = "create", date = day.iso(day.month(today, 1)), openRevision = openRevision - 1 }
    noctalia.state.set(shared.result, { token = pending.token, ok = true, date = day.month(today, 1) })
  elseif kind == "probe-editor-cancel" then
    editor = nil
    monthWheel.reset(wheel)
    render()
  elseif kind == "probe-today" then
    jump(today)
  elseif kind == "probe-delete" then
    local source = (tasks.range(snapshot.tasks, selected, selected)[selected] or {})[1]
    if not source then return end
    startDelete(source)
  elseif kind == "probe-stats" then
    if tab ~= "stats" or not yearCache or not yearCache.heatmap then return end
    assert(yearCache.data.total == 1)
  elseif kind == "probe-percent" then
    local grid = yearCache.heatmap
    assert(heatMode == "count")
    grid.children[4].children[2].props.onClick()
  elseif kind == "probe-heat-click" then
    if not yearCache or not yearCache.heatmap or heatMode ~= "percent" then return end
    local first = yearCache.data.first
    local index = today - first + day.weekday(first) - 1
    local cell = yearCache.heatmap.children[3].children[index // 7 + 1].children[index % 7 + 1]
    assert(cell.props.fill == HEAT[5])
    selected = today - 1
    cell.props.onClick()
    assert(tab == "agenda" and selected == today)
  elseif kind == "probe-stats-long" then
    local sample = snapshot.tasks[1]
    local list = {}
    for i = 1, 20 do
      local copy = table.clone(sample)
      copy.id, copy.uid, copy.group = "fixture-" .. tostring(i), "fixture-" .. tostring(i), "fixture-" .. tostring(i)
      copy.base = table.clone(sample.base)
      copy.base.start = day.of(day.parts(today) - 1, 1, 1)
      copy.base.title = "Long habit list " .. tostring(i)
      table.insert(list, copy)
    end
    snapshot = { url = snapshot.url, tasks = list, skipped = 1 }
    monthCache, yearCache, editor, deleting = nil, nil, nil, nil
    openStats()
    statsYear -= 1
    render()
  elseif kind == "probe-stats-ready" then
    if not yearCache or not yearCache.heatmap then return end
    local data = yearCache.data
    assert(#data.habits == 20 and data.months[12].total == 620)
    scrollProbeRev = 1
    render()
  elseif kind == "probe-events" then
    events = {}
    for i = 1, 15 do
      table.insert(events, { first = selected, last = selected, item = {
        id = "event-" .. tostring(i), title = "Calendar event " .. tostring(i), allDay = true,
        startMs = selected * 86400000, endMs = (selected + 1) * 86400000,
        calendarName = "Work", colorHex = "#89b4fa", location = "Meeting room",
      } })
    end
    render()
  elseif kind == "probe-state" then
    noctalia.writeFile(noctalia.getenv("CALDAV_TASKS_TEST_DIR") .. "/ui-state.json", noctalia.json.encode({
      selected = selected, month = dateText(selected, "%Y-%m"), hovered = hovered, wheel = wheel,
      tab = tab, token = payload, editing = editor ~= nil, pending = pending ~= nil,
    }))
  elseif kind == "probe-agenda" and (not monthCache or not monthCache.data or redrawPending) then
    return
  elseif not opened or kind ~= ("probe-" .. tab) then
    return
  end
  noctalia.writeFile(noctalia.getenv("CALDAV_TASKS_TEST_DIR") .. "/" .. kind,
    noctalia.json.encode({ selected = selected, tab = tab }))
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
show_events = true

[bar.default]
start = ["test-tasks"]
center = []
end = []
[widget.test-tasks]
type = "blockedste899/caldav-tasks:tasks"

[shell.animation]
enabled = false
[accessibility]
font_scale = ${CALDAV_TEST_FONT_SCALE:-1.0}
EOF
cat > "$temp/umbriel.toml" <<'EOF'
[general]
xwayland = false
autostart = []
show_cheatsheet = false
EOF
outputs=1
if [[ -n "${CALDAV_TEST_OUTPUT_MODE:-}" ]]; then outputs=0; fi
WLR_BACKENDS=headless WLR_HEADLESS_OUTPUTS="$outputs" WLR_RENDERER=pixman \
    umbriel -c "$temp/umbriel.toml" > "$temp/umbriel.log" 2>&1 &
compositor_pid=$!
display_ready() { compgen -G "$XDG_RUNTIME_DIR/wayland-*" | grep -v '\.lock$'; }
wait_for 'Umbriel socket' display_ready
export WAYLAND_DISPLAY="$(basename "$(display_ready | head -n 1)")"
wait_for 'Umbriel IPC' umbriel outputs
if [[ -n "${CALDAV_TEST_OUTPUT_MODE:-}" ]]; then
    umbriel output-create smoke "$CALDAV_TEST_OUTPUT_MODE" >/dev/null
fi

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
if [[ "${CALDAV_TEST_POINTER:-0}" == 1 ]]; then
    python3 "$root/tests/pointer.py"
fi
wait_for 'navigate away from the current month' panel_probe next-month
jq -e --argjson today "$rid" '.selected != $today' "$temp/probe-next-month" >/dev/null
noctalia msg panel-close blockedste899/caldav-tasks:agenda >/dev/null
rm -- "$temp/probe-agenda"
noctalia msg panel-open blockedste899/caldav-tasks:agenda >/dev/null
wait_for 'agenda after reopening' panel_probe agenda
jq -e --argjson today "$rid" '.selected == $today and .tab == "agenda"' "$temp/probe-agenda" >/dev/null
wait_for 'late result from the previous view' panel_probe old-result
old_result_ignored() {
    noctalia msg plugin blockedste899/caldav-tasks:agenda all probe-state reopen >/dev/null
    jq -e --argjson today "$rid" '.token == "reopen" and .selected == $today and .pending == false' "$temp/ui-state.json"
}
wait_for 'late save does not change the reopened selection' old_result_ignored
wait_for 'events card' panel_probe events
umbriel settle >/dev/null
capture events
wait_for 'delete confirmation UI' panel_probe delete
umbriel settle >/dev/null
capture delete
wait_for 'editor UI' panel_probe editor
umbriel settle >/dev/null
capture editor
noctalia msg panel-close blockedste899/caldav-tasks:agenda >/dev/null
noctalia msg panel-open blockedste899/caldav-tasks:agenda stats >/dev/null
wait_for 'statistics UI' panel_probe stats
umbriel settle >/dev/null
capture stats
wait_for 'switch heatmap mode' panel_probe percent
wait_for '100% cell opens its exact date' panel_probe heat-click
wait_for 'long statistics UI' panel_probe stats-long
wait_for 'full year of daily habits rendered' panel_probe stats-ready
scrolled_to_end() { jq -e '.maximum > 100 and .offset >= (.maximum - 1)' "$temp/ui-scroll.json"; }
if ! wait_for 'bounded statistics viewport and reachable last card' scrolled_to_end; then
    capture stats-overflow
    exit 1
fi
umbriel settle >/dev/null
capture stats-bottom
noctalia msg panel-close blockedste899/caldav-tasks:agenda >/dev/null
rm -- "$temp/probe-agenda"
noctalia msg panel-open blockedste899/caldav-tasks:agenda >/dev/null
wait_for 'default open from statistics selects today in the agenda' panel_probe agenda
jq -e --argjson today "$rid" '.selected == $today and .tab == "agenda"' "$temp/probe-agenda" >/dev/null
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

# A cancellation must survive resync and not cancel the series master.
series="$(jq -c '.tasks[] | select(.base.title == "New habit")' "$snapshot")"
series_url="$(jq -r '.id' <<< "$series")"
series_rid="$(jq -r '.base.start' <<< "$series")"
series_tag="$(jq -r '.etag' <<< "$series")"
send "$(jq -cn --arg u "$series_url" --arg e "$series_tag" --argjson r "$series_rid" \
    '{kind:"delete",token:"delete-one",scope:"one",id:$u,etag:$e,rid:$r}')"
wait_for 'delete just one occurrence' success delete-one
wait_for 'refresh after occurrence deletion' ready
jq -e --arg u "$series_url" '.tasks[] | select(.id == $u) | .base.cancelled == false and .overrides[0].cancelled == true' "$snapshot" >/dev/null

series_tag="$(jq -r --arg u "$series_url" '.tasks[] | select(.id == $u) | .etag' "$snapshot")"
send "$(jq -cn --arg u "$series_url" --arg e "$series_tag" --argjson r "$((series_rid + 1))" \
    '{kind:"delete",token:"delete-series",scope:"all",id:$u,etag:$e,rid:$r}')"
wait_for 'delete whole series' success delete-series
wait_for 'refresh after series deletion' ready
jq -e --arg u "$series_url" '(.tasks | length) == 1 and all(.tasks[]; .id != $u)' "$snapshot" >/dev/null
[[ "$(curl --silent --user test:check-only --output /dev/null --write-out '%{http_code}' "$series_url")" == 404 ]]

send "$(jq -cn --arg date "$day1" '{kind:"create",token:"once",date:$date,title:"Delete me",freq:"ONCE"}')"
wait_for 'one-off creation' success once
wait_for 'refresh after one-off creation' ready
one="$(jq -c '.tasks[] | select(.base.title == "Delete me")' "$snapshot")"
one_url="$(jq -r '.id' <<< "$one")"
one_tag="$(jq -r '.etag' <<< "$one")"
one_rid="$(jq -r '.base.start' <<< "$one")"
# DELETE uses the same optimistic-concurrency protection as PUT.
curl "${curl_opts[@]}" "$one_url" | sed "s/^SUMMARY:.*/SUMMARY:Changed before deletion\\r/" > "$temp/delete-conflict.ics"
curl "${curl_opts[@]}" -X PUT -H 'Content-Type: text/calendar' -H "If-Match: $one_tag" --data-binary "@$temp/delete-conflict.ics" "$one_url"
send "$(jq -cn --arg u "$one_url" --arg e "$one_tag" --argjson r "$one_rid" \
    '{kind:"delete",token:"delete-conflict",scope:"all",id:$u,etag:$e,rid:$r}')"
delete_conflicted() { jq -e '.token == "delete-conflict" and .ok == false and .code == 412' "$result"; }
wait_for 'DELETE conflict protected by server' delete_conflicted
wait_for 'refresh after DELETE conflict' ready
jq -e --arg u "$one_url" '.tasks[] | select(.id == $u) | .base.title == "Changed before deletion"' "$snapshot" >/dev/null
one_tag="$(jq -r --arg u "$one_url" '.tasks[] | select(.id == $u) | .etag' "$snapshot")"
send "$(jq -cn --arg u "$one_url" --arg e "$one_tag" --argjson r "$one_rid" \
    '{kind:"delete",token:"delete-once",scope:"all",id:$u,etag:$e,rid:$r}')"
wait_for 'delete one-off task' success delete-once
wait_for 'refresh after one-off deletion' ready
jq -e '(.tasks | length) == 1 and .tasks[0].overrides[0].done == true' "$snapshot" >/dev/null

# Stop a recurring task from a future occurrence while preserving completed past
# instances, even when a later instance had already been checked/edited.
send "$(jq -cn --arg date "$day1" '{kind:"create",token:"stop-create",date:$date,title:"Stop this habit",freq:"DAILY"}')"
wait_for 'stop-series fixture' success stop-create
wait_for 'refresh stop-series fixture' ready
stop_url="$(jq -r '.tasks[] | select(.base.title == "Stop this habit") | .id' "$snapshot")"
stop_tag="$(jq -r --arg u "$stop_url" '.tasks[] | select(.id == $u) | .etag' "$snapshot")"
send "$(jq -cn --arg u "$stop_url" --arg e "$stop_tag" --argjson r "$rid" \
    '{kind:"toggle",token:"stop-check",id:$u,etag:$e,rid:$r,done:true}')"
wait_for 'past completion before truncation' success stop-check
wait_for 'refresh past completion before truncation' ready
stop_tag="$(jq -r --arg u "$stop_url" '.tasks[] | select(.id == $u) | .etag' "$snapshot")"
send "$(jq -cn --arg u "$stop_url" --arg e "$stop_tag" --argjson r "$((rid + 2))" \
    '{kind:"toggle",token:"stop-check-future",id:$u,etag:$e,rid:$r,done:true}')"
wait_for 'future exception before truncation' success stop-check-future
wait_for 'refresh future exception before truncation' ready
stop_tag="$(jq -r --arg u "$stop_url" '.tasks[] | select(.id == $u) | .etag' "$snapshot")"
send "$(jq -cn --arg u "$stop_url" --arg e "$stop_tag" --argjson r "$((rid + 1))" \
    '{kind:"delete",token:"delete-future",scope:"future",id:$u,etag:$e,rid:$r}')"
wait_for 'delete from selected day onward' success delete-future
wait_for 'refresh after deleting future occurrences' ready
jq -e --arg u "$stop_url" --argjson last "$rid" \
    '.tasks[] | select(.id == $u) | .rule.untilDay == $last and (.overrides | length) == 1 and .overrides[0].done == true' "$snapshot" >/dev/null

if grep -Ei 'caldav-tasks.*(chunk error|runtime error|budget exceeded|exceeded its CPU budget|repeated timeouts|call to .* failed|unknown prop|invalid prop|unexpectedly)' "$temp"/noctalia*.log; then
    exit 1
fi
printf '%s\n' 'Noctalia/Radicale smoke test passed: discovery, creation, completion, panels, scrolling, conflicts, schedule change, restart, occurrence/whole-task deletion and stopping future repeats.'
