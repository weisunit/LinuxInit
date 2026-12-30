#!/usr/bin/env bash
# 在受控替身下走真实 main、参数解析、状态、日志及汇总报告。
set -eu
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
export LINUX_INIT_STATE_DIR="$tmp/state" LINUX_INIT_LOG_DIR="$tmp/log"
export LINUX_INIT_LOCK="$tmp/lock" LINUX_INIT_BACKUP_ROOT="$tmp/backup"
export TEST_BASE="$tmp"
check_run() {
  local expected="$1" code=0
  shift
  bash -c '
    source ./dist/linux-init.sh
    detect_os() { OS_ID=debian; OS_FAMILY=debian; PKG=apt-get; }
    precheck() { :; }
    # 即使回归导致意外执行，也不会触发任何真实系统操作。
    run_cmd() { echo "$*" >> "$TEST_BASE/actions"; return 1; }
    step_1() { echo 1 >> "$TEST_BASE/ran"; hint_reboot test; return 1; }
    step_2() { echo 2 >> "$TEST_BASE/ran"; }
    step_6() { echo 6 >> "$TEST_BASE/ran"; }
    step_9() { echo 9 >> "$TEST_BASE/ran"; }
    step_11() { echo 11 >> "$TEST_BASE/ran"; }
    sleep() { :; }
    main "$@"
  ' bash "$@" > "$tmp/out" 2>&1 || code=$?
  if [[ "$code" != "$expected" ]]; then cat "$tmp/out"; echo "exit $code expected $expected"; exit 1; fi
}
check_run 13 --yes 2 6 9 11
check_run 13 --yes 2 6 9 11 --user linuxinit-test-missing-key
[[ ! -f "$tmp/ran" && ! -f "$tmp/actions" ]]
check_run 20 --yes 2 1 --strict-mirror --reboot
[[ "$(cat "$tmp/ran")" == 1 && ! -f "$tmp/actions" ]]
grep -qx STEP_1_STATUS=failed "$tmp/state/state.env"
grep -q '更换国内软件源.*失败' "$tmp/log/last-report.txt"
check_run 0 --yes 2 6 --keep-firewall --reboot
[[ "$(cat "$tmp/ran")" == $'1\n2' && ! -f "$tmp/actions" ]]
grep -qx FIREWALL_KEPT=1 "$tmp/state/state.env"
grep -q '系统与软件更新.*完成' "$tmp/log/last-report.txt"
check_run 0 --yes 2
[[ "$(cat "$tmp/ran")" == $'1\n2' ]]
check_run 0 --yes --force-step 2
[[ "$(cat "$tmp/ran")" == $'1\n2\n2' ]]
echo "PASS main 参数预检、严格失败、重启保护、报告刷新、跳过和强制重跑"
