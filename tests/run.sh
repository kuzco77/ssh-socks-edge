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
export SSH_SOCKS_HOST="stub-host"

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

if [ "$FAILURES" -gt 0 ]; then
  printf '\n%s test(s) failed\n' "$FAILURES" >&2
  exit 1
fi
printf '\nall tests passed\n'
