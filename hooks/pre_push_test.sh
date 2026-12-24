#!/usr/bin/env bash
#
# Checks hooks/pre-push in a scratch repository, with a stand-in for commit_lint and one for zig.
#
# Run: hooks/pre_push_test.sh. It prints nothing when every case passes.

set -euo pipefail

hook="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/pre-push"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

readonly new_sha="1111111111111111111111111111111111111111"
readonly absent_sha="0000000000000000000000000000000000000000"
readonly push_line="refs/heads/topic $new_sha refs/heads/topic $absent_sha"
readonly delete_line="(delete) $absent_sha refs/heads/topic $new_sha"

# git sets these for a hook, and they would name the repository of the push.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
mkdir -p "$work/tree/zig-out/bin" "$work/bin"
git -C "$work/tree" init --quiet

# Each stand-in writes its arguments to the log, and exits with the status that the case names.
cat > "$work/tree/zig-out/bin/commit_lint" <<'STAND_IN'
#!/usr/bin/env bash
echo "commit_lint $*" >> "$LOG"
exit "$LINT_STATUS"
STAND_IN
cat > "$work/bin/zig" <<'STAND_IN'
#!/usr/bin/env bash
echo "zig $*" >> "$LOG"
exit "$ZIG_STATUS"
STAND_IN
chmod +x "$work/tree/zig-out/bin/commit_lint" "$work/bin/zig"

failures=0

# expect <case> <hook's status> <calls of zig> <commit_lint's status> <zig's status> <line of git>
expect() {
  local name="$1" expected_status="$2" expected_calls="$3" status=0 calls
  : > "$work/log"
  (cd "$work/tree" && LOG="$work/log" LINT_STATUS="$4" ZIG_STATUS="$5" PATH="$work/bin:$PATH" \
    "$hook" origin url <<< "$6") > "$work/output" 2>&1 || status=$?
  calls="$(grep -c '^zig build pre-push$' "$work/log" || true)"
  if [[ "$status" -eq "$expected_status" && "$calls" -eq "$expected_calls" ]]; then
    return 0
  fi
  echo "pre_push_test: $name: exit $status and $calls calls of zig build pre-push," \
    "expected $expected_status and $expected_calls" >&2
  cat "$work/output" >&2
  failures=1
}

expect "a push whose messages and checks pass" 0 1 0 0 "$push_line"
expect "a push whose checks fail" 1 1 0 1 "$push_line"
expect "a push whose messages break a rule" 1 0 1 0 "$push_line"
expect "a push that only deletes a ref" 0 0 0 1 "$delete_line"
exit "$failures"
