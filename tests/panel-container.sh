#!/usr/bin/env bash
# 只在独立、无网络、未挂载宿主机系统目录的临时容器中运行。
set -eu
[[ ${1:-} == --disposable && -f /.dockerenv && $(id -u) == 0 && ! -e /sys/class/net/eth0 ]] || exit 11
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
export LINUX_INIT_STATE_DIR="$scratch/state" LINUX_INIT_LOG_DIR="$scratch/log"
export LINUX_INIT_LOCK="$scratch/lock" LINUX_INIT_BACKUP_ROOT="$scratch/backup"
# systemd 仅由测试替身启动真正的两个二进制。监听端口和 HTTP 都由实际服务提供。
cat > "$scratch/systemctl" <<'STUB'
#!/bin/bash
case "$1" in
  enable|daemon-reload) exit 0 ;;
  start)
    case "$2" in
      1panel-core|1panel-agent)
        "/usr/local/bin/$2" </dev/null >"/tmp/$2.out" 2>&1 200>&- &
        echo $! > "/tmp/$2.pid" ;;
      *) exit 1 ;;
    esac ;;
  is-active|status)
    svc="${!#}"
    kill -0 "$(cat "/tmp/${svc%.service}.pid")" 2>/dev/null || exit 1
    if [[ "$1" == status ]]; then echo "Active: active (running)"; fi ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$scratch/systemctl"
export PATH="$scratch:$PATH"
# shellcheck source=linux-init.sh
source ./dist/linux-init.sh
panel_present && exit 12
package="${2:?指定本地包}"
LINUX_INIT_PANEL_PASSWORD="Test9!$(panel_random 10)"
run_dist() (
  # 只替代检查 systemd 宿主机和加锁的前置函数。
  precheck() { :; }
  main --yes --profile panel-only --panel-package "$package" --panel-port 10586 --panel-user qa_panel
)
run_dist
grep -qx 'STEP_14_STATUS=done' "$STATE_FILE"
grep -q '本次安装 1Panel .*10586' "$REPORT_FILE"
[[ "$(stat -c %a /usr/local/bin/1pctl)" == 700 ]]
profile="$(1pctl user-info 2>/dev/null)"
[[ "$profile" == *qa_panel* && "$profile" == *10586* ]]
if grep -rFq "$LINUX_INIT_PANEL_PASSWORD" "$scratch" /usr/local/bin/1pctl; then echo "FAIL 凭据残留"; exit 1; fi
before="$(sha256sum /usr/local/bin/1pctl)"
run_dist
[[ "$before" == "$(sha256sum /usr/local/bin/1pctl)" ]]
echo "PASS 1Panel 真包安装、HTTP、密码脱敏和重复执行"
