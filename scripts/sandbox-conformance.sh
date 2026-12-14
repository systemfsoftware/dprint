#!/usr/bin/env bash
set -euo pipefail

system="${1:?usage: sandbox-conformance.sh <system>}"

out() { nix build --no-link --print-out-paths ".#$1"; }

sandboxed="$(out "packages.${system}.dprint")/bin/dprint"
unwrapped="$(out "packages.${system}.dprint-unwrapped")/bin/dprint"
probe_raw="$(out "checks.${system}.sandbox-probe-raw")/bin/sandbox-probe"
probe_boxed="$(out "checks.${system}.sandbox-probe")/bin/sandbox-probe"
plugin="$(out "checks.${system}.conformance-plugin")"
deny_ns="$(out "checks.${system}.seccomp-deny-ns")/bin/seccomp-deny-ns"

work="$(mktemp -d)"
cache="$(mktemp -d)"
canary="$(mktemp "${HOME:?HOME is unset}/dprint.canary.XXXXXX")"

portfile="$work/port"
python3 - "$portfile" <<'PY' &
import socket, sys
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", 0))
s.listen(8)
with open(sys.argv[1], "w") as f:
    f.write(str(s.getsockname()[1]))
while True:
    conn, _ = s.accept()
    conn.close()
PY
listener=$!
cleanup() {
  kill "$listener" 2>/dev/null || true
  rm -rf "$work" "$cache"
  rm -f "$canary" "${TMPDIR:-/tmp}/.sandbox-probe-write"
}
trap cleanup EXIT
until [ -s "$portfile" ]; do sleep 0.1; done
port="$(cat "$portfile")"

cd "$work"
ln -s "$canary" symlink-canary
export DPRINT_CACHE_DIR="$cache"

fail() { echo "sandbox conformance: FAIL: $*" >&2; exit 1; }
expect_line() {
  local text="$1" line="$2"
  grep -qxF "$line" <<<"$text" || fail "expected '$line' in: $(tr '\n' ' ' <<<"$text")"
}

control="$(SANDBOX_PROBE_SECRET=leak "$probe_raw" "$canary" "$port")"
expect_line "$control" NET_OK
expect_line "$control" CANARY_READ_OK
expect_line "$control" SYMLINK_CANARY_READ_OK
expect_line "$control" 'SECRET=[leak]'
expect_line "$control" CWD_WRITABLE
expect_line "$control" CACHE_WRITABLE
expect_line "$control" TMPDIR_WRITABLE
expect_line "$control" ETC_PASSWD_READ_OK
expect_line "$control" USR_READ_OK
expect_line "$control" "HOME=${HOME}"
rm -f .sandbox-probe-write "$cache/.sandbox-probe-write" "${TMPDIR:-/tmp}/.sandbox-probe-write"

# tool-sandbox's two-key stand-down. Under an outer filter that denies the namespace calls, SANDBOX_DELEGATED=1 (exactly
# 1) runs the probe unwrapped, and every other value fails closed. Without that filter the signal is refused with 126
# and the probe never runs.
standdown="$(SANDBOX_DELEGATED=1 SANDBOX_PROBE_SECRET=leak TERM=standdown-term LANG=standdown-lang LC_ALL=standdown-lc NO_COLOR=standdown-nocolor FORCE_COLOR=standdown-force HTTP_PROXY=standdown-httpproxy HTTPS_PROXY=standdown-httpsproxy NO_PROXY=standdown-noproxy http_proxy=standdown-httpproxy https_proxy=standdown-httpsproxy no_proxy=standdown-noproxy TMPDIR="$HOME" "$deny_ns" "$probe_boxed" "$canary" "$port")"
expect_line "$standdown" CANARY_READ_OK
expect_line "$standdown" 'SECRET=[]'
expect_line "$standdown" "HOME=$cache/.sandbox-home"
standdown_path="$(sed -n 's/^PATH=//p' <<<"$standdown")"
[ -n "$standdown_path" ] || fail "the stood-down probe did not report PATH"
IFS=: read -ra standdown_parts <<<"$standdown_path"
for part in "${standdown_parts[@]}"; do
  case "$part" in
    /nix/store/*) ;;
    *) fail "the stood-down PATH contains a non-store entry: $part" ;;
  esac
done
expect_line "$standdown" CACHE_WRITABLE
expect_line "$standdown" 'ENV TERM=standdown-term'
expect_line "$standdown" "ENV DPRINT_CACHE_DIR=$cache"
case "$(sed -n 's/^ENV SSL_CERT_FILE=//p' <<<"$standdown")" in
  */ca-bundle.crt) ;;
  *) fail "the stood-down probe did not report the mounted CA bundle path" ;;
esac
standdown_env_keys="$(sed -n '/^ENV_BEGIN$/,/^ENV_END$/p' <<<"$standdown" | sed -n 's/^ENV //; s/=.*//p' | grep -vx -e PWD -e SHLVL -e _ | sort)"
expected_env_keys="$(printf '%s\n' DPRINT_CACHE_DIR FORCE_COLOR HOME HTTP_PROXY HTTPS_PROXY LANG LC_ALL NO_COLOR NO_PROXY PATH SSL_CERT_FILE TERM http_proxy https_proxy no_proxy | sort)"
[ "$standdown_env_keys" = "$expected_env_keys" ] || fail "the stood-down environment keys differ from the allowlist: got [$standdown_env_keys] want [$expected_env_keys]"
for value in "" 0 true yes; do
  if SANDBOX_DELEGATED="$value" "$deny_ns" "$probe_boxed" "$canary" "$port" >/dev/null 2>&1; then
    fail "SANDBOX_DELEGATED='$value' under a filter that denies nesting ran the probe instead of failing closed"
  fi
done
rc=0
refused="$(SANDBOX_DELEGATED=1 "$probe_boxed" "$canary" "$port" 2>&1)" || rc=$?
[ "$rc" -eq 126 ] || fail "SANDBOX_DELEGATED=1 where nesting works exited $rc, not 126"
grep -q 'refusing to stand down sandbox' <<<"$refused" || fail "the refusal did not say why: $refused"
! grep -q CANARY_READ <<<"$refused" || fail "the probe ran although the signal was refused"
rc=0
offline_refused="$(SANDBOX_DELEGATED=1 DPRINT_OFFLINE=1 "$deny_ns" "$probe_boxed" "$canary" "$port" 2>&1)" || rc=$?
[ "$rc" -eq 126 ] || fail "DPRINT_OFFLINE=1 stand-down exited $rc, not 126"
grep -q 'DPRINT_OFFLINE=1 cannot isolate the network' <<<"$offline_refused" || fail "the offline stand-down refusal did not say why: $offline_refused"

SANDBOX_DELEGATED=1 SANDBOX_WRAPPER_DEBUG=1 "$deny_ns" "$probe_boxed" "$canary" "$port" >/dev/null 2>"$work/standdown-debug.err" || fail "the debug stand-down run failed"
[ "$(grep -c 'standing down' "$work/standdown-debug.err")" = 1 ] || fail "the debug stand-down did not print exactly one line: $(cat "$work/standdown-debug.err")"

set +e
( cd / && SANDBOX_DELEGATED=1 "$deny_ns" "$probe_boxed" "$canary" "$port" >"$work/standdown-root.out" 2>"$work/standdown-root.err" )
rc=$?
set -e
[ "$rc" -eq 1 ] || fail "a stand-down from / exited $rc, not 1"
grep -q "refusing to run: the project root '/'" "$work/standdown-root.err" || fail "the stand-down from / did not explain the refusal"
mkdir -p "$work/a directory"
set +e
( cd "$work/a directory" && SANDBOX_DELEGATED=1 "$deny_ns" "$probe_boxed" "$canary" "$port" >"$work/standdown-space.out" 2>"$work/standdown-space.err" )
rc=$?
set -e
[ "$rc" -eq 1 ] || fail "a stand-down from a spaced directory exited $rc, not 1"
grep -q 'refusing to run' "$work/standdown-space.err" || fail "the stand-down from a spaced directory did not explain the refusal"
set +e
SANDBOX_DELEGATED=1 DPRINT_CACHE_DIR=/ "$deny_ns" "$probe_boxed" "$canary" "$port" >"$work/standdown-cache.out" 2>"$work/standdown-cache.err"
rc=$?
set -e
[ "$rc" -eq 1 ] || fail "a stand-down with cache=/ exited $rc, not 1"
grep -q 'refusing to run' "$work/standdown-cache.err" || fail "the stand-down with cache=/ did not explain the refusal"
link_cache="$(mktemp -d "$work/link.XXXXXX")"
target_cache="$(mktemp -d "$work/target.XXXXXX")"
ln -s "$target_cache" "$link_cache/.sandbox-home"
set +e
SANDBOX_DELEGATED=1 DPRINT_CACHE_DIR="$link_cache" "$deny_ns" "$probe_boxed" "$canary" "$port" >"$work/standdown-link.out" 2>"$work/standdown-link.err"
rc=$?
set -e
[ "$rc" -eq 1 ] || fail "a stand-down with a planted .sandbox-home symlink exited $rc, not 1"
grep -q 'is not a plain directory inside the cache directory' "$work/standdown-link.err" || fail "the planted-symlink refusal did not say why: $(cat "$work/standdown-link.err")"
file_cache="$(mktemp -d "$work/file.XXXXXX")"
printf x > "$file_cache/.sandbox-home"
set +e
SANDBOX_DELEGATED=1 DPRINT_CACHE_DIR="$file_cache" "$deny_ns" "$probe_boxed" "$canary" "$port" >"$work/standdown-file.out" 2>"$work/standdown-file.err"
rc=$?
set -e
[ "$rc" -eq 1 ] || fail "a stand-down with a planted .sandbox-home file exited $rc, not 1"
grep -q 'cannot be created inside the cache directory' "$work/standdown-file.err" || fail "the planted-file refusal did not say why: $(cat "$work/standdown-file.err")"
rm -rf "$link_cache" "$file_cache" "$target_cache"
real_cache="$(mktemp -d "$work/realcache.XXXXXX")"
real_expected="$(cd "$real_cache" && pwd -P)/.sandbox-home"
link2_cache="$work/linkcache2"
ln -s "$real_cache" "$link2_cache"
standdown_link2="$(SANDBOX_DELEGATED=1 DPRINT_CACHE_DIR="$link2_cache" "$deny_ns" "$probe_boxed" "$canary" "$port")"
expect_line "$standdown_link2" 'SECRET=[]'
expect_line "$standdown_link2" "HOME=$real_expected"
standdown_slash="$(SANDBOX_DELEGATED=1 DPRINT_CACHE_DIR="$real_cache/" "$deny_ns" "$probe_boxed" "$canary" "$port")"
expect_line "$standdown_slash" "HOME=$real_expected"
mkdir -p "$work/relcache"
rel_expected="$(cd "$work/relcache" && pwd -P)/.sandbox-home"
standdown_rel="$(cd "$work" && SANDBOX_DELEGATED=1 DPRINT_CACHE_DIR=relcache "$deny_ns" "$probe_boxed" "$canary" "$port")"
expect_line "$standdown_rel" "HOME=$rel_expected"
rm -f .sandbox-probe-write "$cache/.sandbox-probe-write" "${TMPDIR:-/tmp}/.sandbox-probe-write"

boxed="$(SANDBOX_PROBE_SECRET=leak "$probe_boxed" "$canary" "$port")"
expect_line "$boxed" NET_OK
expect_line "$boxed" CANARY_READ_DENIED
expect_line "$boxed" SYMLINK_CANARY_READ_DENIED
expect_line "$boxed" 'SECRET=[]'
expect_line "$boxed" CWD_WRITABLE
expect_line "$boxed" CACHE_WRITABLE
expect_line "$boxed" TMPDIR_WRITABLE
expect_line "$boxed" STORE_READONLY
expect_line "$boxed" ETC_PASSWD_READ_DENIED
expect_line "$boxed" USR_READ_DENIED
expect_line "$boxed" HOME=/home/sandbox
[ -e .sandbox-probe-write ] || fail "the sandboxed probe could not write the project root"
[ ! -e "${TMPDIR:-/tmp}/.sandbox-probe-write" ] || fail "the sandboxed probe's /tmp write landed on the host"
boxed_path="$(sed -n 's/^PATH=//p' <<<"$boxed")"
[ -n "$boxed_path" ] || fail "the sandboxed probe did not report PATH"
IFS=: read -ra path_parts <<<"$boxed_path"
for part in "${path_parts[@]}"; do
  case "$part" in
    /nix/store/*) ;;
    *) fail "the sandboxed PATH contains a non-store entry: $part" ;;
  esac
done
rm -f .sandbox-probe-write "$cache/.sandbox-probe-write"

offline="$(DPRINT_OFFLINE=1 SANDBOX_PROBE_SECRET=leak "$probe_boxed" "$canary" "$port")"
expect_line "$offline" NET_DENIED
expect_line "$offline" CACHE_READONLY
expect_line "$offline" CANARY_READ_DENIED
expect_line "$offline" 'SECRET=[]'
rm -f .sandbox-probe-write "$cache/.sandbox-probe-write"

set +e
( cd / && "$sandboxed" --version >"$work/guard-root.out" 2>"$work/guard-root.err" )
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "the wrapper ran from / instead of refusing it"
grep -q 'refusing to run' "$work/guard-root.err" || fail "the wrapper did not explain the refusal from /"

mkdir -p "$work/a directory"
set +e
( cd "$work/a directory" && "$sandboxed" --version >"$work/guard-space.out" 2>"$work/guard-space.err" )
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "the wrapper accepted a working directory outside [A-Za-z0-9_/.-]"
grep -q 'refusing to run' "$work/guard-space.err" || fail "the wrapper did not explain the refusal of a spaced directory"

set +e
DPRINT_CACHE_DIR=/ "$sandboxed" --version >"$work/guard-cache.out" 2>"$work/guard-cache.err"
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "the wrapper accepted / as the cache directory"
grep -q 'refusing to run' "$work/guard-cache.err" || fail "the wrapper did not explain the refusal of a / cache directory"

set +e
DPRINT_CACHE_DIR="$HOME" "$sandboxed" --version >"$work/guard-home.out" 2>"$work/guard-home.err"
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "the wrapper accepted the home directory as the cache directory"
grep -q 'refusing to run' "$work/guard-home.err" || fail "the wrapper did not explain the refusal of a home cache directory"

fixture="$work/fixture"
mkdir -p "$fixture"
cp "$plugin" "$fixture/json-plugin.wasm"
printf '{\n  "json": {},\n  "plugins": [\n    "./json-plugin.wasm"\n  ]\n}\n' > "$fixture/dprint.json"
printf '{"a":1}' > "$fixture/unformatted.json"

set +e
( cd "$fixture" && "$sandboxed" check >"$work/check-before.out" 2>&1 )
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "dprint check passed on an unformatted fixture"

( cd "$fixture" && "$sandboxed" fmt >"$work/fmt.out" 2>&1 ) || fail "dprint fmt failed through the wrapper"
( cd "$fixture" && "$sandboxed" check >"$work/check-after.out" 2>&1 ) || fail "dprint check failed after dprint fmt"
[ "$(cat "$fixture/unformatted.json")" != '{"a":1}' ] || fail "dprint fmt did not rewrite the unformatted fixture"

( cd "$fixture" && printf '{"b":2}' > compare-raw.json && "$unwrapped" fmt >/dev/null 2>&1 ) \
  || fail "the unwrapped dprint fmt failed"
( cd "$fixture" && printf '{"b":2}' > compare-boxed.json && "$sandboxed" fmt >/dev/null 2>&1 ) \
  || fail "the sandboxed dprint fmt failed"
cmp -s "$fixture/compare-raw.json" "$fixture/compare-boxed.json" \
  || fail "the sandboxed and unwrapped outputs differ"

echo "sandbox conformance: ok ($system)"
