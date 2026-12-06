#!/usr/bin/env bash
set -euo pipefail

export AGY_RC_FORCE_POSIX=1

REPO_ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
SCRIPT="${REPO_ROOT}/skills/agy-rc-restart/scripts/agy-rc-restart"
INSTALL_SH="${REPO_ROOT}/install.sh"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

assert_contains() {
  local haystack="$1"
  local needle="$2"
  local label="$3"
  if [[ "$haystack" != *"$needle"* ]]; then
    fail "$label: expected to find '$needle'"
  fi
}

assert_not_contains() {
  local haystack="$1"
  local needle="$2"
  local label="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    fail "$label: did not expect to find '$needle'"
  fi
}

TMPDIR_TEST="$(mktemp -d)"
cleanup() {
  rm -rf "$TMPDIR_TEST"
}
trap cleanup EXIT

# 1. Bash syntax check
bash -n "$SCRIPT"
bash -n "$INSTALL_SH"
echo "[PASS] bash -n syntax checks"

# Prepare mock agy executable and temp log
mkdir -p "${TMPDIR_TEST}/bin"
FAKE_AGY="${TMPDIR_TEST}/bin/agy"
cat > "$FAKE_AGY" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  --version)
    echo "agy 9.9.9-test"
    ;;
  remote-control)
    if [[ "${2:-}" == "status" ]]; then
      echo "Remote Control: stopped (mock)"
    fi
    ;;
  update)
    echo "update mock ok"
    ;;
esac
EOF
chmod 755 "$FAKE_AGY"

TEMP_LOG="${TMPDIR_TEST}/rc-restart.log"
printf 'line1\nline2\nline3\nline4\nline5\n' > "$TEMP_LOG"

export AGY_BIN="$FAKE_AGY"
export AGY_RC_LOG="$TEMP_LOG"
unset AGY_RC_NAME || true

# 2. --help
help_out="$("$SCRIPT" --help)"
assert_contains "$help_out" "--wait-pid" "--help"
assert_contains "$help_out" "--reload-only" "--help"
assert_contains "$help_out" "--status" "--help"
assert_contains "$help_out" "--logs" "--help"
echo "[PASS] --help"

# 3. --dry-run
dry_out="$("$SCRIPT" --dry-run --name custom-unix --no-update --delay 5 --wait-pid 12345 --session --sync)"
assert_contains "$dry_out" "Name:        custom-unix" "--dry-run"
assert_contains "$dry_out" "Session:     1" "--dry-run"
assert_contains "$dry_out" "Update:      0" "--dry-run"
assert_contains "$dry_out" "Delay:       5s" "--dry-run"
assert_contains "$dry_out" "Wait PID:    12345" "--dry-run"

reload_dry_out="$("$SCRIPT" --dry-run --reload-only --delay 5)"
assert_contains "$reload_dry_out" "Update:      0" "--dry-run --reload-only"
assert_contains "$reload_dry_out" "Delay:       5s" "--dry-run --reload-only"
echo "[PASS] --dry-run"

# 4. --logs
logs_out="$("$SCRIPT" --logs 2)"
assert_contains "$logs_out" "last 2 of 5 lines" "--logs 2"
assert_contains "$logs_out" "line4" "--logs 2"
assert_contains "$logs_out" "line5" "--logs 2"
assert_not_contains "$logs_out" "line3" "--logs 2"

missing_log_out="$(AGY_RC_LOG="${TMPDIR_TEST}/missing.log" "$SCRIPT" --logs)"
assert_contains "$missing_log_out" "Log file not found" "missing --logs"
echo "[PASS] --logs"

# 5. --status
status_out="$("$SCRIPT" --status)"
assert_contains "$status_out" "agy 9.9.9-test" "--status"
assert_contains "$status_out" "Remote Control: stopped (mock)" "--status"
assert_contains "$status_out" "Restart lock:" "--status"
echo "[PASS] --status"

# 6. --sync worker run with mock agy (verifies lock cleanup + log write)
sync_log="${TMPDIR_TEST}/sync-test.log"
sync_out="$(AGY_RC_LOG="$sync_log" "$SCRIPT" --sync --no-update --delay 0 --name mock-host)"
assert_contains "$sync_out" "Restart sequence finished." "--sync"
if [[ -d "${TMPDIR_TEST}/rc-restart.lock.d" ]]; then
  fail "--sync left lock directory behind"
fi
echo "[PASS] --sync with mock agy"

# 7. Invalid argument -> exit 2
set +e
"$SCRIPT" --definitely-invalid >/dev/null 2>&1
rc=$?
set -e
if (( rc != 2 )); then
  fail "invalid option expected exit 2, got $rc"
fi
echo "[PASS] invalid-arg exit 2"

# 8. install.sh --dry-run
install_out="$(AGY_GEMINI_DIR="${TMPDIR_TEST}/gemini" "$INSTALL_SH" --prefix "${TMPDIR_TEST}/prefix" --install-skill --install-plugin --dry-run)"
assert_contains "$install_out" "Dry run" "install.sh --dry-run"
assert_contains "$install_out" "Install skill:" "install.sh --dry-run"
assert_contains "$install_out" "Install plugin:" "install.sh --dry-run"
if [[ -d "${TMPDIR_TEST}/prefix" ]]; then
  fail "install.sh --dry-run created prefix dir"
fi
echo "[PASS] install.sh --dry-run"

echo "All agy-rc-restart Unix tests passed."
