#!/usr/bin/env bash
# 只读预演、依赖与失败路径，不能修改宿主机。
set -eu
cd "$(dirname "$0")/.."
root="$(mktemp -d)"
trap 'rm -rf -- "$root"' EXIT
export LINUX_INIT_STATE_DIR="$root/state" LINUX_INIT_LOG_DIR="$root/log"
export LINUX_INIT_LOCK="$root/lock" LINUX_INIT_BACKUP_ROOT="$root/backup"
unset LINUX_INIT_PANEL_PASSWORD
plan() {
  local expected="$1" order
  shift
  bash -c 'source "$1"; shift; panel_present() { return 1; }; main --dry-run "$@"' _ "$src" "$@" > "$root/plan"
  order="$(awk '/^\[dry-run\] [ 0-9][0-9] /{print $2}' "$root/plan" | paste -sd ' ' -)"
  [[ "$order" == "$expected" ]] || { echo "错误顺序 $order，期望 $expected"; exit 1; }
}
for src in ./linux-init.sh ./dist/linux-init.sh; do
  plan '10 14 13' --profile panel
  plan '14 13' --profile panel-only
  plan '3 8 13' --profile core
  plan '10 13' --profile docker
  plan '3 8 10 14 13' --profile web
  plan '10 14 13' --with-docker --with-1panel
  plan '14 13' --force-step 14
  plan '14 13' --panel-port 10333 --panel-user myadmin --panel-allow-ip 192.0.2.4
  grep -q '10333.*myadmin.*192.0.2.4' "$root/plan"
  plan '6 10 14 13' 14 10 6 13 14
  grep -q '保留防火墙和 SELinux' "$root/plan"
  bash "$src" --dry-run --all > "$root/all"
  if grep -q '1Panel' "$root/all"; then exit 1; fi
  bash "$src" --check > "$root/check"
  grep -q '可用磁盘' "$root/check"
done
[[ ! -e "$LINUX_INIT_STATE_DIR" && ! -e "$LINUX_INIT_LOG_DIR" && ! -e "$LINUX_INIT_LOCK" ]]
# shellcheck source=linux-init.sh
source ./linux-init.sh
VENDOR_TMP="$root"
docker_fresh_installer vendor/DockerInstallation.sh "$root/fresh"
if grep -Eq '^[[:space:]]+uninstall_original_version$' "$root/fresh"; then exit 1; fi
if docker_fresh_installer /dev/null "$root/wrong"; then exit 1; fi
for arch in arm64 aarch64 amd64 x86_64 armv7l riscv64 ppc64le s390x; do
  panel_arch "$arch"
  [[ "${#PANEL_DIGEST}" == 64 ]]
done
if panel_arch mips 2>/dev/null; then exit 1; fi
panel_password_ok 'Test!9_12345'
if panel_password_ok 'A1bad+variable'; then exit 1; fi
panel_present() { return 1; }
ss() { if [[ "${!#}" == *10086 ]]; then echo occupied; fi; }
panel_choose_port
[[ "$PANEL_PORT" == 10087 ]]
panel_has_tty() { return 1; }
if panel_preflight 2>"$root/err"; then exit 1; fi
grep -q 'LINUX_INIT_PANEL_PASSWORD' "$root/err"
if command -v sha256sum >/dev/null; then
  PANEL_PACKAGE="$root/invalid"
  echo corrupted > "$PANEL_PACKAGE"
  if panel_extract 2>"$root/err"; then exit 1; fi
  grep -q 'SHA256' "$root/err"
  [[ ! -e "$PANEL_DIR" ]]
fi
PANEL_ALLOW_IP=192.0.2.2
run_cmd() { echo "$*" >> "$root/actions"; }
panel_firewall() { echo ufw; }
panel_allow_client
grep -qx 'ufw allow proto tcp from 192.0.2.2 to any port 10087' "$root/actions"
panel_firewall() { echo firewalld; }
session_nic() { echo eth0; }
firewall-cmd() { echo public; }
panel_allow_client
[[ "$(grep -c 'zone=public .*address="192.0.2.2/32" port port="10087".*accept' "$root/actions")" == 2 ]]
# 检查 Docker 重用，不修改配置、加入用户组或调用安装器。
PROFILE=panel
state_set() { :; }
docker() { :; }
timeout() {
  case "$*" in
    '20 docker version '*) echo 28 ;;
    '20 docker compose version') return 0 ;;
    *) return 1 ;;
  esac
}
configure_docker() { exit 80; }
step_10 >/dev/null
timeout() { return 1; }
if step_10 > /dev/null 2>&1; then exit 1; fi
RUN_STATUS[10]=failed
panel_require_tools() { exit 81; }
if step_14 2>/dev/null; then exit 1; fi
panel_present() { return 0; }
panel_services() { return 0; }
step_14 >/dev/null
panel_services() { return 1; }
if step_14 >/dev/null 2>&1; then exit 1; fi
echo "PASS 1Panel 预演、参数、端口、校验、访问规则、Docker 复用及失败保护"
