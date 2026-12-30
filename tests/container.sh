#!/usr/bin/env bash
# 仅在新建、用完即删且不发布端口的 Debian / Ubuntu 测试容器中运行。
# 需要 openssh-server openssh-client sudo iproute2 netplan.io 和 util-linux。
set -eu
[[ -f /.dockerenv && "$EUID" == 0 && "${1:-}" == --disposable ]] || {
  echo "仅限临时 Docker 容器，详见 README" >&2; exit 1
}
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
export LINUX_INIT_STATE_DIR="$tmp/state" LINUX_INIT_LOG_DIR="$tmp/log"
export LINUX_INIT_LOCK="$tmp/lock" LINUX_INIT_BACKUP_ROOT="$tmp/backup"
# shellcheck source=linux-init.sh
source ./linux-init.sh
detect_os
state_init
export VENDOR_TMP="$tmp"
mkdir -p "$LOG_DIR" /run/sshd
ssh-keygen -A
ssh-keygen -q -t ed25519 -N '' -f "$tmp/key"
ssh-keygen -q -t ed25519 -N '' -f "$tmp/key2"
# 模拟 systemd 服务管理，但使用真正的 sshd、ss 和 SSH 客户端。
systemctl() {
  case "$1" in
    is-active|is-enabled) return 1 ;;
    reload-or-restart)
      if [[ -f "$tmp/fail" ]]; then
        [[ "$SSH_TRANSACTION" == 0 ]] && return 0
        return 1
      fi
      /usr/sbin/sshd -o "PidFile=$tmp/sshd.pid" ;;
    *) echo "unexpected systemctl: $*" >&2; return 1 ;;
  esac
}
login() {
  ssh -o UserKnownHostsFile="$tmp/known_hosts" -o StrictHostKeyChecking=accept-new \
      -o BatchMode=yes -o ConnectTimeout=5 -i "$1" -p 25437 "$TARGET_USER@127.0.0.1" sudo -n id -u
}
parse_args 5 9 11 --yes --nic eth0:192.0.2.10/24:192.0.2.1 --user "initqa$$" \
    --pubkey-file "$tmp/key.pub" --ssh-port 25437
validate_plan
before="$(ip -4 -o addr show dev eth0)"
run_module 5
[[ "$before" == "$(ip -4 -o addr show dev eth0)" ]]
grep -q 'via: 192.0.2.1' /etc/netplan/99-linux-init.yaml
run_module 9
account_has_keys "$TARGET_USER"
# 追加第二把公钥并重复执行，两把密钥均应有效。
parse_args --pubkey-file "$tmp/key2.pub"
collect_pubkeys
write_authorized_keys
write_authorized_keys
[[ "$(wc -l < "/home/$TARGET_USER/.ssh/authorized_keys")" == 2 ]]
run_module 11
[[ "$(login "$tmp/key")" == 0 && "$(login "$tmp/key2")" == 0 ]]
sha256sum /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf > "$tmp/expected"
# 新运行使用新备份，重载失败须恢复已有的 00-linux-init.conf。
export BACKUP_DIR="$tmp/next"
parse_args --ssh-port 25438 --force-step 11
touch "$tmp/fail"
if run_module 11; then echo "expected rollback" >&2; exit 1; fi
sha256sum -c "$tmp/expected"
[[ "$(login "$tmp/key")" == 0 ]]
run_module 13 >/dev/null
grep -q '25437' "$REPORT_FILE"
[[ "$(state_get STEP_11_STATUS)" == failed ]]
echo "PASS $PRETTY_NAME 账户、公钥合并、SSH 登录与回滚、Netplan、报告"
