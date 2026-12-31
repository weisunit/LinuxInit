#!/usr/bin/env bash
# 本机只运行预演和纯函数，写入均在临时目录中。
set -eu
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
export LINUX_INIT_STATE_DIR="$tmp/state" LINUX_INIT_LOG_DIR="$tmp/log"
export LINUX_INIT_LOCK="$tmp/lock" LINUX_INIT_BACKUP_ROOT="$tmp/backup"
count=0
pass() { count=$((count+1)); }
fail() { echo "FAIL: $*" >&2; exit 1; }
expect() { "$@" || fail "$@"; pass; }
reject() { if "$@" >/dev/null 2>&1; then fail "unexpected success: $*"; fi; pass; }
invalid() {
  local rc=0
  bash linux-init.sh --dry-run "$@" > "$tmp/out" 2>&1 || rc=$?
  [[ "$rc" == 13 ]] || fail "exit $rc: $*"
  pass
}

bash build.sh --check
for f in linux-init.sh dist/linux-init.sh init.sh build.sh; do expect bash -n "$f"; done
for f in linux-init.sh dist/linux-init.sh; do
  bash "$f" --dry-run --with-nvidia --with-docker --keep-firewall --reboot --user demo > "$tmp/${f##*/}.$count"
  expect grep -q '保留防火墙' "$tmp/${f##*/}.$count"
  bash "$f" --dry-run 12 10 10 5 --nic eth0:192.0.2.10/24:none > "$tmp/out"
  expect grep -q '不自动激活' "$tmp/out"
  expect grep -q '安装或配置 Docker' "$tmp/out"
  expect grep -Eq '选择驱动|仅 Ubuntu 支持' "$tmp/out"
  [[ "$(grep -c '安装或配置 Docker' "$tmp/out")" == 1 ]] || fail "duplicate"
  bash "$f" --dry-run --force-step 8 > "$tmp/out"
  reject grep '更新软件' "$tmp/out"
  [[ ! -e "$LINUX_INIT_STATE_DIR" && ! -e "$LINUX_INIT_LOG_DIR" && ! -e "$LINUX_INIT_LOCK" && ! -e "$LINUX_INIT_BACKUP_ROOT" ]] || fail "dry-run wrote files"
done
invalid --ssh-port
invalid --ssh-port 00022
invalid --ssh-port 65536
invalid --hostname a..b
invalid --user root
invalid --user --yes
invalid --pubkey-url https://alice@127.0.0.1/keys
invalid --pubkey-url http://example.org/keys
invalid --dns 1.1.1.1,
invalid --timezone ../../etc/passwd
invalid --force-step 15
invalid --profile unknown
invalid --profile panel 6
invalid --profile panel --all
invalid --profile panel-only --with-docker
invalid --profile docker --with-1panel
invalid --panel-port 80
invalid --panel-port 99999
invalid --panel-port 12345 --ssh-port 12345
invalid --panel-user 'bad;id'
invalid --panel-allow-ip 0.0.0.0/0
invalid --panel-package /missing/1panel.tar.gz
invalid --panel-password example
invalid --panel-password=secret_sentinel
reject grep -q secret_sentinel "$tmp/out"
LINUX_INIT_PANEL_PASSWORD='not-valid' invalid --profile panel
invalid --nvidia-driver '-y'
invalid --with-cuda=13-x
invalid --hosts-entry $'10.0.0.2 abc\n10.0.0.1 bad'
invalid --nic 'eth0:192.168.01.8/24:none'
invalid --nic 'eth0:192.0.2.8/24:none:1.1.1.1]'
invalid --nic 'eth0:192.0.2.8/24:none' --nic 'eth0:192.0.2.9/24:none'
invalid --nic '../test:192.0.2.4/24:none'
invalid --mirror 'test;echo'
# shellcheck source=linux-init.sh
source ./linux-init.sh
expect valid_ipv4 192.0.2.8
reject valid_ipv4 127.1.2.3
reject valid_ipv4 10.0.0.08
reject valid_ipv4 255.255.255.255
expect valid_hosts_entry '10.2.3.4 web-01 web-01.test'
reject valid_hosts_entry '10.2.3.4'
expect url_is_safe https://github.com/name.keys
reject public_ip 169.254.169.254
reject public_ip 172.30.1.1
reject public_ip 100.64.0.1
reject valid_pubkey 'ssh-ed25519 AAAA bogus'
expect valid_dns 8.8.8.8,1.1.1.1
expect valid_port 65535
expect test "$(cuda_max_for_driver 620)" = 13-5
expect test "$(cuda_max_for_driver 575)" = 12-9
map_gpu_arch 'tesla v100'
reject driver_matches nvidia-driver-590
reject driver_matches nvidia-driver-580-open
expect driver_matches nvidia-driver-580-server
map_gpu_arch 'geforce rtx 5090'
expect driver_matches nvidia-driver-580-open
reject driver_matches nvidia-driver-580
state_init
state_set VAL 'x=y\z'
expect test "$(state_get VAL)" = 'x=y\z'
state_set STEP_12_STATUS pending
skip_module 12 >/dev/null
expect test "$(state_get STEP_12_STATUS)" = pending
hint_reboot reboot >/dev/null
hint_reboot reboot >/dev/null
expect test "$(state_get REBOOT_HINT_N)" = 1
# 模拟重启后再次调度，已处理的报告仍应刷新。
parse_args --with-nvidia
step_12() { echo ok > "$tmp/resumed"; }
run_module 12 >/dev/null
expect test -s "$tmp/resumed"
expect test "$(state_get STEP_12_STATUS)" = "done"
state_set STEP_13_STATUS "done"
reject already_done 13
step_9() { return 1; }
step_11() { fail "ssh must not run"; }
reject run_module 9
run_module 11 >/dev/null
expect test "${RUN_STATUS[11]}" = skipped

if [[ "$(uname)" == Linux ]]; then
  f="$tmp/hosts"
  echo localhost > "$f"
  chmod 644 "$f"
  backup_file "$f" >/dev/null
  append_block "$f" machine hostname
  backup_file "$f" >/dev/null
  append_block "$f" host1 hosts
  append_block "$f" host2 hosts
  expect grep -qx machine "$f"
  expect grep -qx host2 "$f"
  reject grep -qx host1 "$f"
  expect test "$(stat -c %a "$f")" = 644
  expect test "$(cat "$BACKUP_DIR$f")" = localhost
  echo "$MARK_BEGIN" >> "$f"
  cp "$f" "$tmp/orig"
  reject append_block "$f" other
  expect test "$(cat "$f")" = "$(cat "$tmp/orig")"
  # 伪造下载失败、被篡改的脚本，再验证成功路径。整个过程不访问公网。
  mkdir "$tmp/bin"
  cat > "$tmp/bin/curl" <<'MOCK'
#!/bin/bash
while [[ $# -gt 0 && "$1" != -o ]]; do shift; done
case "$MOCK_DOWNLOAD" in
  bad) cp dist/linux-init.sh "$2"; echo '# wrong hash' >> "$2" ;;
  good) [[ "$2" == *.tar.gz ]] && exit 1; cp dist/linux-init.sh "$2" ;;
  *) exit 1 ;;
esac
MOCK
  chmod +x "$tmp/bin/curl"
  export PATH="$tmp/bin:$PATH" LINUX_INIT_DEST="$tmp/download"
  echo saved > "$LINUX_INIT_DEST"
  export MOCK_DOWNLOAD=bad
  reject bash init.sh --version
  expect grep -qx saved "$LINUX_INIT_DEST"
  export MOCK_DOWNLOAD=good
  expect bash init.sh --version
  expect grep -qx saved "$LINUX_INIT_DEST"
fi
echo "PASS $count checks ($(uname))"
bash tests/scheduler.sh
bash tests/panel.sh
if command -v python3 >/dev/null; then python3 tests/guide.py; else echo "SKIP 向导终端测试需要 Python 3"; fi
