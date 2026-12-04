#!/usr/bin/env bash
# Self-contained test harness for ssh-socks-edge. No network, no real ssh, no real browser.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$REPO_DIR/bin/ssh-socks-edge"
TMP_ROOT="$(mktemp -d)"
STUB_DIR="$TMP_ROOT/stubs"
TEST_PORT="${SSH_SOCKS_TEST_PORT:-14080}"
FAILURES=0

mkdir -p "$STUB_DIR"

# Never read the machine's real config, and never depend on its real host.
export SSH_SOCKS_CONFIG="$TMP_ROOT/no-such-config"
export SSH_SOCKS_SSH_CONFIG="$TMP_ROOT/no-such-ssh-config"
export SSH_SOCKS_HOST="stub-host"

# Nothing here may reach the real launchd agents, logs or installed app bundle.
export SSH_SOCKS_AGENT_DIR="$TMP_ROOT/agents"
export SSH_SOCKS_LOG_DIR="$TMP_ROOT/logs"
export SSH_SOCKS_MENUBAR_APP="$TMP_ROOT/no-such-app.app"

cleanup() {
  local pid
  pid="$(lsof -nP -iTCP@127.0.0.1:"$TEST_PORT" -sTCP:LISTEN -t 2>/dev/null | head -n 1)"
  if [ -n "$pid" ]; then
    kill "$pid" 2>/dev/null || true
  fi
  rm -rf "$TMP_ROOT"
}
trap cleanup EXIT

pass() {
  printf '  ok   %s\n' "$1"
}

fail() {
  printf '  FAIL %s\n' "$1" >&2
  printf '       %s\n' "$2" >&2
  FAILURES=$((FAILURES + 1))
}

assert_contains() {
  local haystack="$1" needle="$2" label="$3"
  case "$haystack" in
    *"$needle"*) pass "$label" ;;
    *) fail "$label" "expected to contain: $needle | got: $haystack" ;;
  esac
}

assert_not_contains() {
  local haystack="$1" needle="$2" label="$3"
  case "$haystack" in
    *"$needle"*) fail "$label" "expected NOT to contain: $needle | got: $haystack" ;;
    *) pass "$label" ;;
  esac
}

assert_status() {
  local expected="$1" actual="$2" label="$3"
  if [ "$expected" = "$actual" ]; then
    pass "$label"
  else
    fail "$label" "expected exit $expected, got $actual"
  fi
}

printf 'test: usage and argument parsing\n'

out="$("$SCRIPT" --help 2>&1)"
status=$?
assert_status 0 "$status" "--help exits 0"
assert_contains "$out" "Usage:" "--help prints usage"

out="$("$SCRIPT" --bogus 2>&1)"
status=$?
assert_status 2 "$status" "unknown option exits 2"
assert_contains "$out" "unknown option: --bogus" "unknown option names the flag"

printf 'test: status reporting\n'

out="$(SSH_SOCKS_PORT="$TEST_PORT" "$SCRIPT" --status 2>&1)"
status=$?
assert_status 0 "$status" "--status exits 0 when tunnel is down"
assert_contains "$out" "not running" "--status reports a down tunnel"
assert_contains "$out" "$TEST_PORT" "--status names the port"

printf 'test: tunnel startup\n'

cat >"$STUB_DIR/ssh" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" > "$TMP_ROOT/ssh-args"
if [ "\${STUB_SSH_FAIL:-0}" = "1" ]; then
  printf 'ssh: connect to host stub port 22: Connection refused\n' >&2
  exit 255
fi
nc -l 127.0.0.1 $TEST_PORT >/dev/null 2>&1 &
exit 0
STUB
chmod +x "$STUB_DIR/ssh"

export PATH="$STUB_DIR:$PATH"

# cold start: ssh is invoked with the exact dynamic-forward flags
rm -f "$TMP_ROOT/ssh-args"
out="$(SSH_SOCKS_PORT="$TEST_PORT" SSH_SOCKS_EDGE_BIN=/usr/bin/true SSH_SOCKS_EDGE_PROFILE="$TMP_ROOT/profile-tunnel" "$SCRIPT" 2>&1)"
status=$?
assert_status 0 "$status" "cold start exits 0"
ssh_args="$(cat "$TMP_ROOT/ssh-args" 2>/dev/null || printf '')"
assert_contains "$ssh_args" "-f -N -D 127.0.0.1:$TEST_PORT" "ssh uses loopback dynamic forward"

# idempotency: tunnel already up, ssh must not be invoked again
rm -f "$TMP_ROOT/ssh-args"
SSH_SOCKS_PORT="$TEST_PORT" SSH_SOCKS_EDGE_BIN=/usr/bin/true SSH_SOCKS_EDGE_PROFILE="$TMP_ROOT/profile-tunnel" "$SCRIPT" >/dev/null 2>&1
if [ -f "$TMP_ROOT/ssh-args" ]; then
  fail "existing tunnel is reused" "ssh was invoked despite a live listener"
else
  pass "existing tunnel is reused"
fi

# teardown the stub listener before testing the failure path
stub_pid="$(lsof -nP -iTCP@127.0.0.1:"$TEST_PORT" -sTCP:LISTEN -t 2>/dev/null | head -n 1)"
[ -n "$stub_pid" ] && kill "$stub_pid" 2>/dev/null
sleep 1

# ssh failure must be loud and must not launch a browser
out="$(STUB_SSH_FAIL=1 SSH_SOCKS_PORT="$TEST_PORT" SSH_SOCKS_EDGE_BIN=/usr/bin/true SSH_SOCKS_EDGE_PROFILE="$TMP_ROOT/profile-tunnel" "$SCRIPT" 2>&1)"
status=$?
if [ "$status" -ne 0 ]; then
  pass "ssh failure exits non-zero"
else
  fail "ssh failure exits non-zero" "expected non-zero exit, got 0"
fi
assert_contains "$out" "ssh failed to open the tunnel" "ssh failure is reported"

printf 'test: browser launch\n'

cat >"$STUB_DIR/edge-stub" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" > "$TMP_ROOT/edge-args"
exit 0
STUB
chmod +x "$STUB_DIR/edge-stub"

test_profile="$TMP_ROOT/profile"
rm -f "$TMP_ROOT/edge-args"
SSH_SOCKS_PORT="$TEST_PORT" \
  SSH_SOCKS_EDGE_BIN="$STUB_DIR/edge-stub" \
  SSH_SOCKS_EDGE_PROFILE="$test_profile" \
  "$SCRIPT" https://example.com >/dev/null 2>&1

# the browser is backgrounded, so give the stub a moment to write its argv
sleep 1
edge_args="$(cat "$TMP_ROOT/edge-args" 2>/dev/null || printf '')"

assert_contains "$edge_args" "--user-data-dir=$test_profile" "edge uses the dedicated profile"
assert_contains "$edge_args" "--proxy-server=socks5://127.0.0.1:$TEST_PORT" "edge points at the SOCKS5 proxy"
assert_contains "$edge_args" "--proxy-bypass-list=<-loopback>" "edge routes loopback through the tunnel"
assert_contains "$edge_args" "https://example.com" "edge receives forwarded URLs"
assert_not_contains "$edge_args" "socks4" "edge does not fall back to socks4"

if [ -d "$test_profile" ]; then
  pass "profile directory is created"
else
  fail "profile directory is created" "missing: $test_profile"
fi

out="$(SSH_SOCKS_PORT="$TEST_PORT" SSH_SOCKS_EDGE_BIN="$TMP_ROOT/no-such-edge" "$SCRIPT" 2>&1)"
status=$?
if [ "$status" -ne 0 ]; then
  pass "missing Edge binary exits non-zero"
else
  fail "missing Edge binary exits non-zero" "expected non-zero exit, got 0"
fi
assert_contains "$out" "$TMP_ROOT/no-such-edge" "missing Edge binary names the path"

printf 'test: menu bar CLI surface\n'

# exit_ip is the only caller of curl, so stubbing it keeps the suite offline.
cat >"$STUB_DIR/curl" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" > "$TMP_ROOT/curl-args"
printf '203.0.113.7\n'
exit 0
STUB
chmod +x "$STUB_DIR/curl"

# start from a known-down tunnel
leftover_pid="$(lsof -nP -iTCP@127.0.0.1:"$TEST_PORT" -sTCP:LISTEN -t 2>/dev/null | head -n 1)"
[ -n "$leftover_pid" ] && kill "$leftover_pid" 2>/dev/null
sleep 1

rm -f "$TMP_ROOT/curl-args"
out="$(SSH_SOCKS_PORT="$TEST_PORT" "$SCRIPT" --state 2>&1)"
status=$?
assert_status 0 "$status" "--state exits 0 when the tunnel is down"
assert_contains "$out" "state=down" "--state reports a down tunnel"
assert_contains "$out" "port=$TEST_PORT" "--state reports the port"
assert_contains "$out" "host=stub-host" "--state reports the host"
if [ -f "$TMP_ROOT/curl-args" ]; then
  fail "--state makes no network call" "curl was invoked"
else
  pass "--state makes no network call"
fi

out="$(SSH_SOCKS_PORT="$TEST_PORT" "$SCRIPT" --ip 2>&1)"
status=$?
if [ "$status" -ne 0 ]; then
  pass "--ip with no tunnel exits non-zero"
else
  fail "--ip with no tunnel exits non-zero" "expected non-zero exit, got 0"
fi
assert_contains "$out" "not running" "--ip with no tunnel says so"

rm -f "$TMP_ROOT/ssh-args" "$TMP_ROOT/edge-args"
out="$(SSH_SOCKS_PORT="$TEST_PORT" SSH_SOCKS_EDGE_BIN="$STUB_DIR/edge-stub" \
  SSH_SOCKS_EDGE_PROFILE="$TMP_ROOT/profile-start" "$SCRIPT" --start 2>&1)"
status=$?
assert_status 0 "$status" "--start exits 0"
assert_contains "$out" "running" "--start reports a live tunnel"
ssh_args="$(cat "$TMP_ROOT/ssh-args" 2>/dev/null || printf '')"
assert_contains "$ssh_args" "-f -N -D 127.0.0.1:$TEST_PORT" "--start opens the dynamic forward"
sleep 1
if [ -f "$TMP_ROOT/edge-args" ]; then
  fail "--start never launches the browser" "the Edge stub was invoked"
else
  pass "--start never launches the browser"
fi

out="$(SSH_SOCKS_PORT="$TEST_PORT" "$SCRIPT" --state 2>&1)"
assert_contains "$out" "state=up" "--state reports a live tunnel"
assert_contains "$out" "pid=" "--state reports the tunnel pid"

rm -f "$TMP_ROOT/curl-args"
out="$(SSH_SOCKS_PORT="$TEST_PORT" "$SCRIPT" --ip 2>&1)"
status=$?
assert_status 0 "$status" "--ip exits 0 with a live tunnel"
assert_contains "$out" "203.0.113.7" "--ip prints the observed address"
curl_args="$(cat "$TMP_ROOT/curl-args" 2>/dev/null || printf '')"
assert_contains "$curl_args" "--socks5-hostname 127.0.0.1:$TEST_PORT" "--ip measures through the tunnel"

printf 'test: stopping the tunnel\n'

# earlier blocks may have left a stub listener alive; clear it first
leftover_pid="$(lsof -nP -iTCP@127.0.0.1:"$TEST_PORT" -sTCP:LISTEN -t 2>/dev/null | head -n 1)"
[ -n "$leftover_pid" ] && kill "$leftover_pid" 2>/dev/null
sleep 1

# no tunnel running: --stop is a successful no-op
out="$(SSH_SOCKS_PORT="$TEST_PORT" "$SCRIPT" --stop 2>&1)"
status=$?
assert_status 0 "$status" "--stop with no tunnel exits 0"
assert_contains "$out" "not running" "--stop with no tunnel says so"

# bring a stub listener up, then stop it
nc -l 127.0.0.1 "$TEST_PORT" >/dev/null 2>&1 &
sleep 1
out="$(SSH_SOCKS_PORT="$TEST_PORT" "$SCRIPT" --stop 2>&1)"
status=$?
assert_status 0 "$status" "--stop with a live tunnel exits 0"
assert_contains "$out" "stopped" "--stop reports termination"
sleep 1

out="$(SSH_SOCKS_PORT="$TEST_PORT" "$SCRIPT" --status 2>&1)"
assert_contains "$out" "not running" "--status confirms the tunnel is gone"

printf 'test: host configuration\n'

# no host anywhere: refuse before touching ssh
rm -f "$TMP_ROOT/ssh-args"
out="$(env -u SSH_SOCKS_HOST SSH_SOCKS_PORT="$TEST_PORT" SSH_SOCKS_EDGE_BIN=/usr/bin/true \
  SSH_SOCKS_EDGE_PROFILE="$TMP_ROOT/profile-tunnel" "$SCRIPT" 2>&1)"
status=$?
if [ "$status" -ne 0 ]; then
  pass "missing host exits non-zero"
else
  fail "missing host exits non-zero" "expected non-zero exit, got 0"
fi
assert_contains "$out" "SSH_SOCKS_HOST" "missing host names the variable to set"
assert_contains "$out" "--setup" "missing host points at --setup"
if [ -f "$TMP_ROOT/ssh-args" ]; then
  fail "missing host never invokes ssh" "ssh was invoked with no host configured"
else
  pass "missing host never invokes ssh"
fi

# a config file supplies the host when the environment does not
config_file="$TMP_ROOT/config"
cat >"$config_file" <<'CONFIG'
SSH_SOCKS_HOST="${SSH_SOCKS_HOST:-config-host}"
CONFIG
rm -f "$TMP_ROOT/ssh-args"
env -u SSH_SOCKS_HOST SSH_SOCKS_CONFIG="$config_file" SSH_SOCKS_PORT="$TEST_PORT" \
  SSH_SOCKS_EDGE_BIN=/usr/bin/true SSH_SOCKS_EDGE_PROFILE="$TMP_ROOT/profile-tunnel" \
  "$SCRIPT" >/dev/null 2>&1
ssh_args="$(cat "$TMP_ROOT/ssh-args" 2>/dev/null || printf '')"
assert_contains "$ssh_args" "config-host" "config file supplies the host"

printf 'test: launchd supervision\n'

# launchctl is stubbed so the suite never bootstraps a real agent.
TUNNEL_PLIST="$SSH_SOCKS_AGENT_DIR/local.ssh-socks-edge.tunnel.plist"
MENUBAR_PLIST="$SSH_SOCKS_AGENT_DIR/local.ssh-socks-edge.menubar.plist"

cat >"$STUB_DIR/launchctl" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$TMP_ROOT/launchctl-args"
case "\$1" in
  bootstrap)
    nc -l 127.0.0.1 $TEST_PORT >/dev/null 2>&1 &
    ;;
  bootout)
    pid="\$(lsof -nP -iTCP@127.0.0.1:$TEST_PORT -sTCP:LISTEN -t 2>/dev/null | head -n 1)"
    if [ -n "\$pid" ]; then kill "\$pid" 2>/dev/null; fi
    ;;
esac
exit 0
STUB
chmod +x "$STUB_DIR/launchctl"

clear_port() {
  local pid
  pid="$(lsof -nP -iTCP@127.0.0.1:"$TEST_PORT" -sTCP:LISTEN -t 2>/dev/null | head -n 1)"
  if [ -n "$pid" ]; then
    kill "$pid" 2>/dev/null
  fi
  sleep 1
}

run_cli() {
  SSH_SOCKS_PORT="$TEST_PORT" SSH_SOCKS_EDGE_BIN="$STUB_DIR/edge-stub" \
    SSH_SOCKS_EDGE_PROFILE="$TMP_ROOT/profile-agents" "$SCRIPT" "$@" 2>&1
}

clear_port
rm -f "$TUNNEL_PLIST" "$MENUBAR_PLIST" "$TMP_ROOT/launchctl-args"

# an unsupervised tunnel must still ask ssh to notice a peer that went away
rm -f "$TMP_ROOT/ssh-args"
run_cli --start >/dev/null 2>&1
ssh_args="$(cat "$TMP_ROOT/ssh-args" 2>/dev/null || printf '')"
assert_contains "$ssh_args" "-o ServerAliveInterval=10" "ssh probes for a dead peer"
assert_contains "$ssh_args" "-o ServerAliveCountMax=3" "ssh gives up after three missed probes"
assert_contains "$ssh_args" "-o ExitOnForwardFailure=yes" "ssh fails when the forward cannot be opened"
assert_contains "$ssh_args" "-o ControlPath=none" "ssh owns its connection instead of joining a ControlMaster"
clear_port

# default is off, and reading the state must stay free of launchctl
rm -f "$TMP_ROOT/launchctl-args"
out="$(run_cli --auto)"
assert_contains "$out" "auto-reconnect: off" "--auto defaults to off"
out="$(run_cli --state)"
assert_contains "$out" "auto=off" "--state reports auto-reconnect off"
assert_contains "$out" "keep=off" "--state reports keep running off"
if [ -f "$TMP_ROOT/launchctl-args" ]; then
  fail "--state does not shell out to launchctl" "launchctl was invoked"
else
  pass "--state does not shell out to launchctl"
fi

out="$(run_cli --auto bogus)"
status=$?
assert_status 2 "$status" "--auto rejects an unknown word"
assert_contains "$out" "takes on or off" "--auto names the valid words"

# turning it on writes the agent and hands the port to launchd
out="$(run_cli --auto on)"
status=$?
assert_status 0 "$status" "--auto on exits 0"
assert_contains "$out" "auto-reconnect: on" "--auto on reports the new state"
plist="$(cat "$TUNNEL_PLIST" 2>/dev/null || printf '')"
assert_contains "$plist" "local.ssh-socks-edge.tunnel" "the tunnel agent carries its label"
assert_contains "$plist" "--supervise" "the tunnel agent runs the foreground tunnel"
assert_contains "$plist" "<key>KeepAlive</key>" "the tunnel agent is restarted when ssh exits"
assert_contains "$plist" "<key>RunAtLoad</key>" "the tunnel agent starts at login"
launchctl_args="$(cat "$TMP_ROOT/launchctl-args" 2>/dev/null || printf '')"
assert_contains "$launchctl_args" "bootstrap" "--auto on bootstraps the agent"
out="$(run_cli --state)"
assert_contains "$out" "auto=on" "--state reports auto-reconnect on"
assert_contains "$out" "state=up" "--auto on leaves the tunnel up"

# stopping must take the supervisor with it, or the tunnel would come straight back
out="$(run_cli --stop)"
status=$?
assert_status 0 "$status" "--stop exits 0 with a supervised tunnel"
assert_contains "$out" "auto-reconnect: off" "--stop turns auto-reconnect off"
if [ -f "$TUNNEL_PLIST" ]; then
  fail "--stop removes the tunnel agent" "the plist is still on disk"
else
  pass "--stop removes the tunnel agent"
fi
clear_port

# turning it off again must not drop a tunnel that was already carrying traffic
run_cli --auto on >/dev/null 2>&1
rm -f "$TMP_ROOT/ssh-args"
out="$(run_cli --auto off)"
status=$?
assert_status 0 "$status" "--auto off exits 0"
assert_contains "$out" "auto-reconnect: off" "--auto off reports the new state"
if [ -f "$TUNNEL_PLIST" ]; then
  fail "--auto off removes the tunnel agent" "the plist is still on disk"
else
  pass "--auto off removes the tunnel agent"
fi
ssh_args="$(cat "$TMP_ROOT/ssh-args" 2>/dev/null || printf '')"
assert_contains "$ssh_args" "-f -N -D 127.0.0.1:$TEST_PORT" "--auto off reopens an unsupervised tunnel"
clear_port

printf 'test: the supervised tunnel command\n'

rm -f "$TMP_ROOT/ssh-args"
out="$(run_cli --supervise)"
status=$?
assert_status 0 "$status" "--supervise exits with ssh"
ssh_args="$(cat "$TMP_ROOT/ssh-args" 2>/dev/null || printf '')"
assert_contains "$ssh_args" "-N -D 127.0.0.1:$TEST_PORT" "--supervise opens the dynamic forward"
assert_contains "$ssh_args" "-o BatchMode=yes" "--supervise never waits on a prompt"
assert_contains "$ssh_args" "-o ControlPath=none" "--supervise owns its connection, so the forward outlives the handshake"
assert_not_contains "$ssh_args" "-f " "--supervise keeps ssh in the foreground"
clear_port

# a port that is already taken must not be shadowed by a second tunnel
nc -l 127.0.0.1 "$TEST_PORT" >/dev/null 2>&1 &
sleep 1
out="$(run_cli --supervise)"
status=$?
if [ "$status" -ne 0 ]; then
  pass "--supervise refuses a port that is in use"
else
  fail "--supervise refuses a port that is in use" "expected non-zero exit, got 0"
fi
assert_contains "$out" "already in use" "--supervise says why it refused"
clear_port

printf 'test: keeping the menu bar app running\n'

rm -f "$TMP_ROOT/launchctl-args"
out="$(SSH_SOCKS_MENUBAR_APP="$TMP_ROOT/no-such.app" run_cli --keep-running on)"
status=$?
if [ "$status" -ne 0 ]; then
  pass "--keep-running on without an installed app exits non-zero"
else
  fail "--keep-running on without an installed app exits non-zero" "expected non-zero exit, got 0"
fi
assert_contains "$out" "make install" "--keep-running on says how to install the app"
if [ -f "$MENUBAR_PLIST" ]; then
  fail "--keep-running on writes no agent for a missing app" "the plist was written anyway"
else
  pass "--keep-running on writes no agent for a missing app"
fi

fake_app="$TMP_ROOT/fake.app"
mkdir -p "$fake_app/Contents/MacOS"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fake_app/Contents/MacOS/ssh-socks-edge-menubar"
chmod +x "$fake_app/Contents/MacOS/ssh-socks-edge-menubar"

out="$(SSH_SOCKS_MENUBAR_APP="$fake_app" run_cli --keep-running on)"
status=$?
assert_status 0 "$status" "--keep-running on exits 0"
assert_contains "$out" "keep running: on" "--keep-running on reports the new state"
plist="$(cat "$MENUBAR_PLIST" 2>/dev/null || printf '')"
assert_contains "$plist" "local.ssh-socks-edge.menubar" "the menu bar agent carries its label"
assert_contains "$plist" "$fake_app/Contents/MacOS/ssh-socks-edge-menubar" "the menu bar agent runs the installed binary"
assert_contains "$plist" "<key>RunAtLoad</key>" "the menu bar agent starts at login"
assert_contains "$plist" "<key>SuccessfulExit</key>" "the menu bar agent restarts only after a crash"
out="$(run_cli --state)"
assert_contains "$out" "keep=on" "--state reports keep running on"

out="$(SSH_SOCKS_MENUBAR_APP="$fake_app" run_cli --keep-running off)"
status=$?
assert_status 0 "$status" "--keep-running off exits 0"
assert_contains "$out" "keep running: off" "--keep-running off reports the new state"
if [ -f "$MENUBAR_PLIST" ]; then
  fail "--keep-running off removes the menu bar agent" "the plist is still on disk"
else
  pass "--keep-running off removes the menu bar agent"
fi
clear_port

printf 'test: host selection\n'

ssh_config="$TMP_ROOT/ssh_config"
mkdir -p "$TMP_ROOT/ssh_config.d"
cat >"$ssh_config" <<CONFIG
Host *
  ServerAliveInterval 5
Host alpha beta !gamma
  HostName 192.0.2.10
host=delta
Include $TMP_ROOT/ssh_config.d/*.conf
Host web-?
CONFIG
printf 'Host "epsilon" alpha\n' >"$TMP_ROOT/ssh_config.d/extra.conf"

saved_config="$TMP_ROOT/saved-config"
printf 'SSH_SOCKS_TUNNEL_WAIT="${SSH_SOCKS_TUNNEL_WAIT:-5}"\n' >"$saved_config"

# The environment host would override anything saved, so these runs drop it.
run_saved() {
  env -u SSH_SOCKS_HOST SSH_SOCKS_CONFIG="$saved_config" SSH_SOCKS_SSH_CONFIG="$ssh_config" \
    SSH_SOCKS_PORT="$TEST_PORT" SSH_SOCKS_EDGE_BIN="$STUB_DIR/edge-stub" \
    SSH_SOCKS_EDGE_PROFILE="$TMP_ROOT/profile-hosts" "$SCRIPT" "$@" 2>&1
}

out="$(run_saved --hosts </dev/null)"
expected_hosts="$(printf 'alpha\nbeta\ndelta\nepsilon')"
if [ "$out" = "$expected_hosts" ]; then
  pass "--hosts lists concrete aliases once, following Include"
else
  fail "--hosts lists concrete aliases once, following Include" "got: $(printf '%s' "$out" | tr '\n' ' ')"
fi

out="$(run_saved --host </dev/null)"
assert_contains "$out" "--setup" "--host with nothing saved points at --setup"

out="$(run_saved --host '-oProxyCommand=touch /tmp/pwned' </dev/null)"
status=$?
assert_status 2 "$status" "--host rejects a name ssh would read as an option"
out="$(run_saved --host 'x$(id)' </dev/null)"
status=$?
assert_status 2 "$status" "--host rejects a name the sourced config would execute"
assert_not_contains "$(cat "$saved_config")" "SSH_SOCKS_HOST" "a rejected host is never saved"

# picking from the list: a bad answer is asked again, and auto-reconnect is declined
rm -f "$TUNNEL_PLIST"
out="$(printf 'nope\n2\nn\n' | run_saved --setup)"
status=$?
assert_status 0 "$status" "--setup exits 0"
assert_contains "$out" "Enter a number from the list" "--setup asks again after a bad answer"
assert_contains "$out" "host: beta" "--setup reports the picked host"
assert_contains "$out" "auto-reconnect: off" "--setup reports auto-reconnect declined"
saved="$(cat "$saved_config")"
assert_contains "$saved" 'SSH_SOCKS_HOST="${SSH_SOCKS_HOST:-beta}"' "--setup saves the host so the environment still wins"
assert_contains "$saved" "SSH_SOCKS_TUNNEL_WAIT" "--setup keeps the rest of the config"
if [ -f "$TUNNEL_PLIST" ]; then
  fail "declining auto-reconnect writes no agent" "the plist was written anyway"
else
  pass "declining auto-reconnect writes no agent"
fi
out="$(run_saved --state </dev/null)"
assert_contains "$out" "host=beta" "the saved host is used on the next run"

# switching hosts moves a running tunnel instead of leaving it on the old host
clear_port
run_saved --start </dev/null >/dev/null
rm -f "$TMP_ROOT/ssh-args"
out="$(run_saved --host delta </dev/null)"
status=$?
assert_status 0 "$status" "--host exits 0"
saved="$(cat "$saved_config")"
assert_contains "$saved" ":-delta}" "--host saves the new host"
assert_not_contains "$saved" ":-beta}" "--host replaces the old host line"
ssh_args="$(cat "$TMP_ROOT/ssh-args" 2>/dev/null || printf '')"
assert_contains "$ssh_args" " delta" "--host reopens a running tunnel on the new host"
clear_port

# accepting auto-reconnect in setup hands the picked host to launchd
out="$(printf '1\ny\n' | run_saved --setup)"
status=$?
assert_status 0 "$status" "--setup with auto-reconnect exits 0"
assert_contains "$out" "auto-reconnect: on" "--setup turns auto-reconnect on when asked"
plist="$(cat "$TUNNEL_PLIST" 2>/dev/null || printf '')"
assert_contains "$plist" "<string>alpha</string>" "the tunnel agent carries the picked host"

# a supervised tunnel has the host baked into its agent, so switching rewrites it
run_saved --host epsilon </dev/null >/dev/null
plist="$(cat "$TUNNEL_PLIST" 2>/dev/null || printf '')"
assert_contains "$plist" "<string>epsilon</string>" "--host rewrites the supervised tunnel's host"
assert_not_contains "$plist" "<string>alpha</string>" "--host drops the old host from the agent"
run_saved --auto off </dev/null >/dev/null
clear_port

if [ "$FAILURES" -gt 0 ]; then
  printf '\n%s test(s) failed\n' "$FAILURES" >&2
  exit 1
fi
printf '\nall tests passed\n'
