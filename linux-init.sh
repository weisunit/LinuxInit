#!/usr/bin/env bash
# ==============================================================================
#  LinuxInit —— Linux 新装系统通用初始化脚本
#  版本: 1.2.0    需求文档: v0.9
#
#  用法: bash linux-init.sh [模块ID...] [选项]     （无参数 = 交互主菜单）
#  模块: 1=换源 2=更新 3=时区 4=主机名 5=网络 6=防火墙 7=调优 8=软件
#        9=用户 10=Docker 11=SSH加固 12=NVIDIA 13=报告 14=1Panel
#
#  兼容: Debian 11/12/13, Ubuntu 20.04~26.04, Rocky/Alma 8~10, CentOS Stream 9/10,
#        RHEL 8~10（尽力支持: CentOS 7.9 / RHEL 7 / openEuler 等）
#  要求: root 身份 + bash >= 4.0 + systemd
# ==============================================================================
if (( BASH_VERSINFO[0] < 4 )); then
  echo "LinuxInit requires Bash 4+ (Linux). 请使用 Bash 4 或更新版本。" >&2
  exit 11
fi
set -u
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  set +x
  # 避免密码传给包管理器及第三方脚本
  export -n LINUX_INIT_USER_PASSWORD LINUX_INIT_PANEL_PASSWORD
  PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
fi

SCRIPT_VERSION="1.2.0"
REQ_DOC_VERSION="v0.9"

# ---------------------------------------------------------------- 路径与常量
SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"

STATE_DIR="${LINUX_INIT_STATE_DIR:-/var/lib/linux-init}"
STATE_FILE="$STATE_DIR/state.env"
LOG_DIR="${LINUX_INIT_LOG_DIR:-/var/log/linux-init}"
BACKUP_ROOT="${LINUX_INIT_BACKUP_ROOT:-/root/linux-init-backup}"
LOCK_FILE="${LINUX_INIT_LOCK:-/var/lock/linux-init.lock}"

RUN_TS="$(date +%Y%m%d-%H%M%S)-$$"
BACKUP_DIR="$BACKUP_ROOT/$RUN_TS"
LOG_FILE="$LOG_DIR/$RUN_TS.log"
REPORT_FILE="$LOG_DIR/last-report.txt"

VENDOR_TMP=""
MARK_BEGIN="# >>> linux-init >>> (由 LinuxInit 管理，勿手工编辑)"
MARK_END="# <<< linux-init <<<"

# dist 单文件内嵌的 vendor 脚本（build.sh 打包时替换；源码形态保持占位符）
VENDOR_MAIN_B64="__VENDOR_MAIN_B64__"
VENDOR_DOCKER_B64="__VENDOR_DOCKER_B64__"

# ---------------------------------------------------------------- 运行开关
ASSUME_YES=0 DRY_RUN=0 FORCE=0 STRICT_MIRROR=0 KEEP_FIREWALL=0 SELINUX_ENFORCING=0
SKIP_MIRRORS=0 SKIP_UPDATE=0 SKIP_TIME=0 SKIP_USER=0 SKIP_SSH=0
ARG_TUNE="mild" ARG_TOOLS="" ARG_TOOLS_SET=0
WITH_DOCKER=0 WITH_NVIDIA=0 WITH_CUDA=0 ARG_CUDA_VER=""
ARG_HOSTNAME="" ARG_TIMEZONE="" TARGET_USER="" SUDO_REQUIRE_PASSWORD=0
ARG_PUBKEY_FILE="" ARG_PUBKEY_URL="" ARG_SSH_PORT=""
ARG_MIRROR="" ARG_DOCKER_REGISTRY="" ARG_NVIDIA_DRIVER=""
ARG_DNS=""
ARG_ALL=0 REBOOT_AUTO=0 SHOW_HELP=0 SHOW_VERSION=0 FORCE_STEP=""
RUN_MODULES=() ARG_NICS=() ARG_HOSTS_ENTRIES=() ARG_PUBKEYS=()
STEP_RESULT="" NET_BACKEND="" REBOOT_THIS_RUN=0
BOOT_ID="$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || true)"
SSH_TRANSACTION=0

# ---------------------------------------------------------------- 系统信息
OS_FAMILY="" OS_ID="" OS_VER="" OS_VER_MAJOR="" PKG="" SSH_SVC="" SUDO_GROUP=""
SSHD_BIN="/usr/sbin/sshd"
FAILED_MODULES=()
PUBKEYS=() NIC_PLAN=() USER_PASSWORD=""

# ---------------------------------------------------------------- 颜色
if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
  C_RED=$'\033[31m'    C_GREEN=$'\033[32m'  C_YELLOW=$'\033[33m'
  C_CYAN=$'\033[36m'   C_GRAY=$'\033[90m'   C_BOLD=$'\033[1m'  C_OFF=$'\033[0m'
else
  C_RED="" C_GREEN="" C_YELLOW="" C_CYAN="" C_GRAY="" C_BOLD="" C_OFF=""
fi

# ---------------------------------------------------------------- 基础输出
info() { printf '%s[INFO]%s %s\n'  "$C_CYAN"   "$C_OFF" "$*"; }
ok()   { printf '%s[ OK ]%s %s\n'  "$C_GREEN"  "$C_OFF" "$*"; }
warn() { printf '%s[WARN]%s %s\n'  "$C_YELLOW" "$C_OFF" "$*"; }
err()  { printf '%s[FAIL]%s %s\n'  "$C_RED"    "$C_OFF" "$*" >&2; }
hr()   { printf '%s%s%s\n' "$C_GRAY" "────────────────────────────────────────────────────" "$C_OFF"; }
die()  { local code="$1"; shift; err "$*"; exit "$code"; }

# 红字提示（危险操作说明，始终醒目）
danger() { printf '%s[!!] %s%s\n' "$C_RED$C_BOLD" "$*" "$C_OFF"; }

# ---------------------------------------------------------------- 交互
# confirm "提示" [默认y|n]  —— 返回 0=确认；--yes 模式自动确认
confirm() {
  local prompt="$1" def="${2:-n}" ans hint="[y/N]"
  [[ "$def" == "y" ]] && hint="[Y/n]"
  if [[ $ASSUME_YES -eq 1 ]]; then info "$prompt → --yes 自动确认"; return 0; fi
  while true; do
    read -r -p "$(printf '%s%s %s%s ' "$C_YELLOW" "$prompt" "$hint" "$C_OFF")" ans </dev/tty || return 1
    case "${ans,,}" in
      "")     [[ "$def" == "y" ]] && return 0 || return 1 ;;
      y|yes)  return 0 ;;
      n|no)   return 1 ;;
      *)      warn "请输入 y 或 n" ;;
    esac
  done
}

# ---------------------------------------------------------------- 命令执行
# 仅通过独立参数传递命令，不拼接 shell 字符串。
run_cmd() {
  [[ $DRY_RUN -eq 1 ]] && { info "[dry-run] $*"; return 0; }
  # 最小镜像可能已清空 APT 索引，单独执行安装模块时按需补齐。
  if [[ "$1" == apt-get && "${2:-}" == install ]] &&
     ! compgen -G '/var/lib/apt/lists/*_Packages*' >/dev/null; then
    info "APT 索引为空，先刷新软件列表"
    apt-get -o Acquire::Retries=3 -o APT::Update::Error-Mode=any update || return 1
  fi
  info "\$ $*"
  "$@"
}

# 同目录原子替换，拒绝覆盖链接或特殊文件。
write_file() {
  local f="$1" mode="${2:-644}" tmp
  if (( DRY_RUN )); then info "[dry-run] 将写入: $f (mode $mode)"; cat >/dev/null; return 0; fi
  [[ ! -L "$f" && ( ! -e "$f" || -f "$f" ) ]] || { err "拒绝覆盖链接或特殊文件: $f"; return 1; }
  tmp="$(mktemp "${f%/*}/.linux-init.XXXXXX")" || return 1
  if ! cat > "$tmp" || ! chmod "$mode" "$tmp" || ! mv -f -- "$tmp" "$f"; then
    rm -f -- "$tmp"
    err "写入失败: $f"; return 1
  fi
  if command -v restorecon >/dev/null 2>&1; then restorecon "$f" || return 1; fi
}

# 每个文件只备份本轮最初的版本，避免主机名与网络步骤互相覆盖备份。
backup_file() {
  local f="$1" dest="$BACKUP_DIR$1"
  [[ -f "$f" && ! -e "$dest" ]] || return 0
  if (( DRY_RUN )); then info "[dry-run] 将备份: $f"; return 0; fi
  (umask 077; mkdir -p -- "${dest%/*}" && cp -a -- "$f" "$dest") || {
    err "备份失败，中止修改: $f"; return 1
  }
  info "已备份: $f → $dest"
}
restore_file() {
  local f="$1"
  if [[ -f "$BACKUP_DIR$f" ]]; then
    cp -a -- "$BACKUP_DIR$f" "$f"
  else
    rm -f -- "$f"
  fi
}

# 分组标记使多个模块可共同维护 /etc/hosts。残缺标记不能导致文件被截断。
update_block() {
  local f="$1" content="$2" where="$3" ns="${4:-}" old="" mode=644
  local begin="$MARK_BEGIN${ns:+ [$ns]}" end="$MARK_END${ns:+ [$ns]}"
  if [[ -f "$f" ]]; then
    mode="$(stat -c %a "$f")" || return 1
    old="$(awk -v b="$begin" -v e="$end" '
      $0 == b { if (inside) exit 1; inside = 1; next }
      $0 == e { if (!inside) exit 1; inside = 0; next }
      !inside {print}
      END { if (inside) exit 1 }
    ' "$f")" || { err "配置标记不完整: $f"; return 1; }
  fi
  {
    if [[ "$where" == append && -n "$old" ]]; then printf '%s\n' "$old"; fi
    printf '%s\n' "$begin" "$content" "$end"
    if [[ "$where" == prepend && -n "$old" ]]; then printf '%s\n' "$old"; fi
  } | write_file "$f" "$mode"
}
append_block() { update_block "$1" "$2" append "${3:-}"; }
prepend_block() { update_block "$1" "$2" prepend "${3:-}"; }

# 状态仅作数据读取，不 source。
state_init() {
  (( DRY_RUN )) && return 0
  (umask 077; mkdir -p "$STATE_DIR" && touch "$STATE_FILE" && chmod 600 "$STATE_FILE")
}
state_get() {
  [[ -r "$STATE_FILE" ]] || return 0
  awk -v k="$1" 'index($0,k "=")==1 {v=substr($0,length(k)+2)} END{print v}' "$STATE_FILE"
}
state_set() {
  (( DRY_RUN )) && return 0
  local k="$1" v="$2" tmp
  [[ "$k" =~ ^[A-Z0-9_]+$ && "$v" != *$'\n'* && "$v" != *$'\r'* ]] || die 12 "无效状态字段: $k"
  tmp="$(mktemp "$STATE_DIR/.state.XXXXXX")" || die 12 "无法创建临时状态文件"
  if ! awk -v k="$k" 'index($0,k "=")!=1' "$STATE_FILE" >"$tmp" ||
     ! printf '%s=%s\n' "$k" "$v" >>"$tmp" || ! mv -f -- "$tmp" "$STATE_FILE"; then
    rm -f -- "$tmp"; die 12 "无法保存初始化进度"
  fi
}

# 重启提醒（多条累计）
hint_reboot() {
  local n i
  REBOOT_THIS_RUN=1
  n="$(state_get REBOOT_HINT_N)"
  [[ "$n" =~ ^[1-9][0-9]{0,2}$ ]] || n=0
  for ((i=1; i<=n; i++)); do [[ "$(state_get "REBOOT_HINT_$i")" == "$1" ]] && return 0; done
  n=$((n + 1))
  state_set "REBOOT_HINT_${n}" "$1"
  state_set REBOOT_HINT_N "$n"
  warn "需重启生效: $1"
}

# ---------------------------------------------------------------- 校验函数
valid_hostname() {
  local h="${1,,}"
  [[ -n "$h" && ${#h} -le 253 ]] || return 1
  [[ "$h" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$ ]]
}
valid_username() {
  [[ "$1" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || return 1
  case "$1" in
    root|daemon|bin|sys|adm|tty|disk|lp|mail|news|uucp|operator|man|nobody|dbus|sshd|messagebus|chrony*|systemd*) return 1 ;;
  esac
  return 0
}
valid_ipv4() {
  local ip="$1"
  [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  local o IFS='.'
  read -r -a o <<< "$ip"
  local x
  for x in "${o[@]}"; do [[ "$x" == 0 || "$x" != 0* ]] && (( 10#$x <= 255 )) || return 1; done
  (( o[0] > 0 && o[0] != 127 && o[0] < 224 )) || return 1
  return 0
}
valid_cidr() {
  local c="$1"
  [[ "$c" =~ ^(.+)/([0-9]|[12][0-9]|3[0-2])$ ]] || return 1
  valid_ipv4 "${BASH_REMATCH[1]}"
}
valid_pubkey() {
  local k="$1"
  [[ "$k" != *$'\n'* && "$k" != *$'\r'* &&
     "$k" =~ ^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-(ssh-ed25519|ecdsa-sha2-nistp256)@openssh.com)[[:space:]]+[A-Za-z0-9+/]+=*($|[[:space:]]) ]] || return 1
  ssh-keygen -lf - <<< "$k" >/dev/null 2>&1
}
valid_dns() {
  local addr addresses
  [[ "$1" =~ ^[0-9.]+(,[0-9.]+)*$ ]] || return 1
  IFS=, read -ra addresses <<< "$1"
  for addr in "${addresses[@]}"; do valid_ipv4 "$addr" || return 1; done
}
valid_hosts_entry() {
  local ip names name
  [[ "$1" != *$'\n'* && "$1" != *$'\r'* ]] || return 1
  read -r ip names <<< "$1"
  valid_ipv4 "$ip" && [[ -n "$names" ]] || return 1
  read -ra names <<< "$names"
  for name in "${names[@]}"; do valid_hostname "$name" || return 1; done
}
valid_port() { [[ "$1" =~ ^[1-9][0-9]{3,4}$ ]] && (( $1 >= 1024 && $1 <= 65535 )); }

# 实际连接固定到经检查的 IPv4，不跟随重定向。
url_is_safe() {
  local host
  [[ "$1" =~ ^https://([A-Za-z0-9.-]+)/[^[:space:]]+$ ]] || return 1
  host="${BASH_REMATCH[1],,}"
  valid_hostname "$host" && [[ "$host" =~ \.[a-z]{2,}$ && "$host" != *.localhost && "$host" != *.local ]]
}
public_ip() {
  valid_ipv4 "$1" || return 1
  [[ ! "$1" =~ ^(10\.|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.|169\.254\.|172\.(1[6-9]|2[0-9]|3[01])\.|192\.(0|168|88\.99)\.|198\.(18|19|51\.100)\.|203\.0\.113\.) ]]
}

prefix_to_mask() {
  local p="$1" b
  b=$(( 0xFFFFFFFF << (32 - p) & 0xFFFFFFFF ))
  echo "$(( (b >> 24) & 255 )).$(( (b >> 16) & 255 )).$(( (b >> 8) & 255 )).$(( b & 255 ))"
}

# ---------------------------------------------------------------- 系统识别
detect_os() {
  if (( DRY_RUN )) && [[ ! -r /etc/os-release ]]; then
    PRETTY_NAME="跨平台预览（目标系统运行时检测）"; return 0
  fi
  [[ -r /etc/os-release ]] || die 11 "无法读取 /etc/os-release：不支持的系统"
  # shellcheck source=/dev/null
  . /etc/os-release
  OS_ID="${ID:-}"; OS_VER="${VERSION_ID:-}"; OS_VER_MAJOR="${OS_VER%%.*}"
  case "$OS_ID" in
    ubuntu|debian|kali|linuxmint|raspbian|armbian|deepin|openkylin) OS_FAMILY="debian" ;;
    rhel|centos|rocky|almalinux|ol|fedora|openeuler|anolis|opencloudos|almalinux-vault) OS_FAMILY="rhel" ;;
    *)
      if [[ "${ID_LIKE:-}" == *debian* ]]; then
        OS_FAMILY="debian"
      elif [[ "${ID_LIKE:-}" == *rhel* || "${ID_LIKE:-}" == *fedora* || "${ID_LIKE:-}" == *centos* ]]; then
        OS_FAMILY="rhel"
      else
        (( FORCE )) || die 11 "不支持的发行版: ${PRETTY_NAME:-$OS_ID}"
        warn "未识别的发行版: ${PRETTY_NAME:-$OS_ID}（--force 按 Debian 系尝试）"
        OS_FAMILY=debian
      fi ;;
  esac
  if [[ "$OS_FAMILY" == debian ]]; then PKG="apt-get"
  elif command -v dnf >/dev/null 2>&1; then PKG="dnf"
  else PKG="yum"; fi
  if [[ "$OS_FAMILY" == "debian" ]]; then
    SSH_SVC="ssh"; SUDO_GROUP="sudo"
  else
    SSH_SVC="sshd"; SUDO_GROUP="wheel"
  fi
  SSHD_BIN="$(command -v sshd || echo /usr/sbin/sshd)"
}

# ---------------------------------------------------------------- vendor 解析
# 单文件优先使用内嵌副本，避免执行落盘目录中同名脚本。
resolve_vendor() {
  local name="$1"
  local b64var="" local_path="$SCRIPT_DIR/vendor/$name"
  case "$name" in
    ChangeMirrors.sh)      b64var="$VENDOR_MAIN_B64" ;;
    DockerInstallation.sh) b64var="$VENDOR_DOCKER_B64" ;;
  esac
  if [[ -n "$b64var" && "$b64var" != __VENDOR_*_B64__ ]]; then
    [[ -n "$VENDOR_TMP" ]] || return 1
    local out="$VENDOR_TMP/$name"
    # GNU base64 -d / BSD base64 -D 双兼容
    printf '%s' "$b64var" | base64 -d > "$out" 2>/dev/null \
      || printf '%s' "$b64var" | base64 -D > "$out" 2>/dev/null \
      || { err "内嵌 vendor 解包失败: $name"; return 1; }
    bash -n "$out" || return 1
    printf '%s[INFO]%s 使用内嵌 vendor 副本: %s\n' "$C_CYAN" "$C_OFF" "$name" >&2
    echo "$out"
    return 0
  fi
  [[ -f "$local_path" ]] || return 1
  echo "$local_path"
}

# 仅清理本脚本创建的 mktemp 目录（模式自检，防止变量异常时误删）
cleanup() {
  if (( SSH_TRANSACTION )); then ssh_rollback; fi
  if [[ -n "$VENDOR_TMP" && -d "$VENDOR_TMP" && "$VENDOR_TMP" == /tmp/linux-init-vendor.* ]]; then
    rm -rf -- "$VENDOR_TMP"
  fi
  return 0
}

# 文本控制台（tty）检测：内核控制台字体无中文字形，中文必然乱码
is_text_console() {
  [[ "${TERM:-}" == "linux" || -z "${TERM:-}" ]] && return 0
  local cm; cm="$(locale charmap 2>/dev/null || echo unknown)"
  [[ "$cm" != "UTF-8" ]]
}

# ---------------------------------------------------------------- 模块元数据
declare -A MODULE_NAME=(
  [1]="更换国内软件源"              [2]="系统与软件更新"          [3]="时区与时间同步"
  [4]="设置主机名"                  [5]="网络配置(多网卡IP/Hosts)" [6]="防火墙与 SELinux"
  [7]="内核参数调优"                [8]="安装常用软件"            [9]="创建用户与sudo"
  [10]="安装 Docker"                [11]="SSH 服务加固"           [12]="NVIDIA 驱动与 CUDA"
  [13]="汇总报告与收尾"              [14]="1Panel 管理面板"
)
MODULE_ORDER=(1 2 3 4 5 6 7 8 9 10 11 12 14 13)

# shellcheck source=lib/panel.sh
source "$SCRIPT_DIR/lib/panel.sh" || exit 12
# shellcheck source=lib/guide.sh
source "$SCRIPT_DIR/lib/guide.sh" || exit 12

# 为第三方脚本使用私有工作目录，避免在调用者的目录中处理固定名称的临时文件。
run_vendor() (
  cd "$VENDOR_TMP" || exit 1
  if (( ASSUME_YES )); then
    bash "$@" --clean-screen false </dev/null
  else
    bash "$@"
  fi
)

backup_repos() {
  local path
  for path in /etc/apt/sources.list /etc/apt/sources.list.d/*.{list,sources} \
              /etc/yum.repos.d/*.repo /usr/share/dnf5/repos.d/*.repo; do
    [[ -f "$path" ]] || continue
    backup_file "$path" || return 1
  done
  return 0
}

# ================================================================ 模块 1: 换源
step_1() {
  local vendor
  vendor="$(resolve_vendor ChangeMirrors.sh)" || {
    warn "未找到 vendor/ChangeMirrors.sh（本地副本缺失）"
    if [[ $STRICT_MIRROR -eq 1 ]]; then err "换源失败（--strict-mirror 硬失败模式）"; return 1; fi
    warn "按默认软失败策略跳过换源（D10）"; STEP_RESULT=skipped; return 0
  }
  local rc=0
  backup_repos || return 1
  if [[ $ASSUME_YES -eq 1 || -n "$ARG_MIRROR" ]]; then
    local src="${ARG_MIRROR:-mirrors.aliyun.com}"
    local -a args=(--source "$src" --protocol https --backup true
                   --upgrade-software false --clean-cache true --ignore-backup-tips)
    if [[ "$OS_FAMILY" == rhel && "$OS_ID" != fedora ]]; then args+=(--install-epel true); else args+=(--install-epel false); fi
    info "按参数换源: $src"
    run_vendor "$vendor" "${args[@]}"; rc=$?
  else
    info "即将运行 linuxmirrors 换源脚本（交互模式；官方推荐：选择镜像站后一路回车）"
    run_vendor "$vendor"; rc=$?
  fi
  if [[ $rc -ne 0 ]]; then
    warn "换源脚本退出码 $rc"
    if [[ $STRICT_MIRROR -eq 1 ]]; then err "换源失败（--strict-mirror）"; return 1; fi
    warn "换源未完成，请检查当前源（可重试模块 1）"; STEP_RESULT=skipped; return 0
  fi
  ok "换源步骤结束"
}

# ================================================================ 模块 2: 更新
step_2() {
  if [[ "$OS_FAMILY" == "debian" ]]; then
    run_cmd apt-get -o Acquire::Retries=3 -o APT::Update::Error-Mode=any update || return 1
    run_cmd apt-get -y -o DPkg::Lock::Timeout=120 -o Dpkg::Options::=--force-confdef \
      -o Dpkg::Options::=--force-confold dist-upgrade || return 1
    if [[ -f /var/run/reboot-required ]]; then
      hint_reboot "系统更新要求重启（/var/run/reboot-required）"
    fi
  else
    run_cmd "$PKG" -y upgrade || return 1
    local latest_installed latest_running
    latest_installed="$(rpm -q kernel 2>/dev/null | sed 's/^kernel-//' | sort -V | tail -1)"
    latest_running="$(uname -r)"
    if [[ -n "$latest_installed" && "$latest_installed" != "$latest_running" ]]; then
      hint_reboot "内核已更新($latest_installed)，当前运行 $latest_running"
    fi
  fi
  ok "系统更新完成"
}

# ================================================================ 模块 3: 时区时间
step_3() {
  local tz="${ARG_TIMEZONE:-Asia/Shanghai}"
  run_cmd timedatectl set-timezone "$tz" || return 1
  state_set INFO_TZ "$tz"
  if ! command -v chronyc >/dev/null 2>&1; then
    info "安装 chrony..."
    run_cmd "$PKG" install -y chrony || return 1
    command -v chronyc >/dev/null || return 1
  fi
  if command -v chronyc >/dev/null 2>&1; then
    local conf="/etc/chrony.conf" svc="chronyd"
    [[ "$OS_FAMILY" == "debian" ]] && { conf="/etc/chrony/chrony.conf"; svc="chrony"; }
    backup_file "$conf" || return 1
    append_block "$conf" "# 国内 NTP 源（模块3）
server ntp.aliyun.com iburst
server ntp.tencent.com iburst
server cn.pool.ntp.org iburst" || return 1
    if ! run_cmd systemctl enable "$svc" || ! run_cmd systemctl restart "$svc"; then
      restore_file "$conf" && systemctl restart "$svc"
      return 1
    fi
    ok "时间同步: chrony 已启用（ntp.aliyun.com / ntp.tencent.com / cn.pool.ntp.org）"
  fi
  local cur_tz; cur_tz="$(timedatectl show -p Timezone --value 2>/dev/null || echo "$tz")"
  ok "时区: $cur_tz"
}

# ================================================================ 模块 4: 主机名
step_4() {
  local hn="$ARG_HOSTNAME"
  if [[ -z "$hn" ]]; then
    if [[ $ASSUME_YES -eq 1 ]]; then info "未指定 --hostname，跳过主机名设置"; return 0; fi
    info "主机名规范: 总长不超过 64 字节，小写字母/数字/连字符，如 web-01、ai-gpu-02（直接回车 = 跳过）"
    read -r -p "$(printf '%s请输入新主机名: %s' "$C_CYAN" "$C_OFF")" hn </dev/tty || return 0
    [[ -z "$hn" ]] && { info "跳过主机名设置"; STEP_RESULT=skipped; return 0; }
  fi
  hn="${hn,,}"
  until valid_hostname "$hn" && (( ${#hn} <= 64 )); do
    warn "非法主机名: $hn（每段 1-63 字符，仅 a-z 0-9 -，连字符不在首尾）"
    read -r -p "$(printf '%s请重新输入主机名(回车跳过): %s' "$C_CYAN" "$C_OFF")" hn </dev/tty || return 0
    [[ -z "$hn" ]] && { info "跳过主机名设置"; STEP_RESULT=skipped; return 0; }
    hn="${hn,,}"
  done
  local old; old="$(hostname)"
  backup_file /etc/hostname && backup_file /etc/hosts || return 1
  run_cmd hostnamectl set-hostname "$hn" || return 1
  append_block /etc/hosts "127.0.1.1	$hn" hostname || { hostnamectl set-hostname "$old"; return 1; }
  state_set INFO_HOSTNAME "$hn"
  ok "主机名: $old → $hn（sudo 不再报 unable to resolve host）"
}

# ================================================================ 模块 5: 网络
list_nics() {
  ip -o link show 2>/dev/null | awk -F': ' '$2 !~ /^lo/ {print $2}' | awk '{print $1}' | sed 's/@.*//' | sort -u
}
nic_ipv4() { ip -o -4 addr show dev "$1" 2>/dev/null | awk '{print $4}' | head -1; }
default_route_nic() { ip route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}'; }
session_nic() {
  local cip="${SSH_CLIENT:-${SSH_CONNECTION:-}}"
  cip="${cip%% *}"
  [[ -z "$cip" ]] && return 1
  ip route get "$cip" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}'
}
nic_gateway() {
  ip route show default 2>/dev/null | awk -v d="$1" '$0 ~ ("dev " d "( |$)") {for(i=1;i<=NF;i++) if($i=="via") print $(i+1); exit}'
}
nic_mode() {
  local n="$1"
  if command -v nmcli >/dev/null 2>&1; then
    local con
    con="$(nmcli -t -f NAME,DEVICE connection show 2>/dev/null | awk -F: -v d="$n" '$2==d{print $1; exit}')"
    [[ -n "$con" ]] && { nmcli -g ipv4.method connection show "$con" 2>/dev/null && return 0; }
  fi
  echo "—"
}
render_nic_table() {
  local -a nics
  mapfile -t nics < <(list_nics)
  local def_r snic i=0 n st ip4 gw mode notes
  def_r="$(default_route_nic || true)"
  snic="$(session_nic 2>/dev/null || true)"
  printf '  %-4s %-12s %-6s %-20s %-16s %-10s %s\n' "序号" "网卡" "状态" "当前IPv4" "网关" "方式" "备注"
  for n in ${nics[@]+"${nics[@]}"}; do
    st="$(cat "/sys/class/net/$n/operstate" 2>/dev/null || echo "?")"
    ip4="$(nic_ipv4 "$n")"; gw="$(nic_gateway "$n")"; mode="$(nic_mode "$n")"
    notes=""
    [[ "$n" == "$def_r" ]] && notes+="默认路由 "
    [[ "$n" == "$snic" ]] && notes+="${C_RED}⚠会话${C_OFF} "
    printf '  %-4s %-12s %-6s %-20s %-16s %-10s %b\n' "$i" "$n" "$st" "${ip4:--}" "${gw:--}" "$mode" "$notes"
    i=$((i + 1))
  done
}
parse_nic_spec() {  # "eth0:CIDR:gw|none[:dns]" → NIC_PLAN+=("nic|cidr|gw|dns")
  local spec="$1" nic cidr gw dns
  IFS=':' read -r nic cidr gw dns <<< "$spec"
  local entry
  [[ "$nic" =~ ^[[:alnum:]_][[:alnum:]_.-]{0,14}$ && "$nic" != lo ]] || { err "无效网卡名: $nic"; return 1; }
  for entry in ${NIC_PLAN[@]+"${NIC_PLAN[@]}"}; do
    [[ "${entry%%|*}" != "$nic" ]] || { err "重复网卡: $nic"; return 1; }
  done
  [[ -z "$dns" ]] || valid_dns "$dns" || { err "无效 DNS"; return 1; }
  valid_cidr "$cidr" || { err "--nic CIDR 非法: $spec（示例 eth0:192.168.1.10/24:192.168.1.1）"; return 1; }
  [[ -n "${gw:-}" ]] || { err "--nic 缺少网关字段（none 表示不配网关）: $spec"; return 1; }
  if [[ "${gw,,}" == "none" ]]; then gw=""; else valid_ipv4 "$gw" || { err "--nic 网关非法: $spec"; return 1; }; fi
  NIC_PLAN+=("$nic|$cidr|$gw|${dns:-${ARG_DNS:-223.5.5.5,119.29.29.29}}")
}
write_hosts_entries() {
  local e body="" count=0
  for e in "${ARG_HOSTS_ENTRIES[@]}"; do
    valid_hosts_entry "$e" || { err "--hosts-entry 需提供 IPv4 和合法主机名"; return 1; }
    body+="$e"$'\n'; count=$((count+1))
  done
  (( count )) || return 0
  backup_file /etc/hosts && append_block /etc/hosts "${body%$'\n'}" hosts || return 1
  ok "Hosts 解析: $count 条已写入 /etc/hosts"
}
validate_netplan() {
  # 复制现有的三层配置，校验合并结果，不提前替换系统中的配置。
  local root dir f
  root="$(mktemp -d "$VENDOR_TMP/netplan.XXXXXX")" || return 1
  for dir in /lib/netplan /etc/netplan /run/netplan; do
    mkdir -p "$root$dir" || return 1
    for f in "$dir"/*.yaml; do
      [[ -f "$f" ]] || continue
      cp -L -- "$f" "$root$f" || return 1
    done
  done
  write_file "$root/etc/netplan/99-linux-init.yaml" 600 <<< "$1" || return 1
  run_cmd netplan generate --root-dir "$root"
}

write_nic_configs() {  # NIC_PLAN → 按系统族落盘
  local entry nic cidr gw dns ip plen con
  # 预校验 + 多网关警告
  local gw_count=0
  for entry in ${NIC_PLAN[@]+"${NIC_PLAN[@]}"}; do
    IFS='|' read -r nic cidr gw dns <<< "$entry"
    [[ -n "$gw" ]] && gw_count=$((gw_count + 1))
    ip -o link show dev "$nic" >/dev/null 2>&1 || { err "网卡不存在: $nic"; return 1; }
  done
  [[ $gw_count -gt 1 ]] && warn "多张网卡配置了默认网关，可能引起路由抖动（D15 策略：仅一张配网关，其余 none）"
  if (( ${#NIC_PLAN[@]} )); then
    for entry in ${NIC_PLAN[@]+"${NIC_PLAN[@]}"}; do
      IFS='|' read -r nic cidr gw dns <<< "$entry"
      info "计划: $nic → $cidr  网关: ${gw:-无}  DNS: ${dns:-—}"
    done
  fi
  if [[ "$(session_nic 2>/dev/null || true)" ]]; then
    local snic; snic="$(session_nic)"
    for entry in ${NIC_PLAN[@]+"${NIC_PLAN[@]}"}; do
      IFS='|' read -r nic cidr gw dns <<< "$entry"
      if [[ "$nic" == "$snic" ]]; then
        danger "计划修改当前 SSH 会话所在网卡($snic)——可能导致断连！建议改配其他网卡或经带外/云控制台操作"
      fi
    done
  fi
  if [[ $ASSUME_YES -eq 0 ]]; then
    confirm "确认按以上计划写入网络配置？（原配置将备份）" n || { info "已取消网卡配置"; NIC_PLAN=(); if (( ! ${#ARG_HOSTS_ENTRIES[@]} )); then STEP_RESULT=skipped; fi; return 0; }
  fi
  local family_mode=""
  if command -v netplan >/dev/null 2>&1 && [[ -d /etc/netplan ]]; then family_mode="netplan"
  elif command -v nmcli >/dev/null 2>&1 && systemctl is-active NetworkManager >/dev/null 2>&1; then family_mode="nmcli"
  elif [[ -d /etc/sysconfig/network-scripts ]]; then family_mode="ifcfg"
  elif [[ -d /etc/network ]]; then family_mode="ifupdown"
  else err "未找到可用的网络配置后端"; return 1; fi
  NET_BACKEND="$family_mode"
  info "网络配置方式: $family_mode"
  case "$family_mode" in
    netplan)
      local yaml="network:"
      yaml+=$'\n'"  version: 2"
      yaml+=$'\n'"  ethernets:"
      for entry in ${NIC_PLAN[@]+"${NIC_PLAN[@]}"}; do
        IFS='|' read -r nic cidr gw dns <<< "$entry"
        yaml+=$'\n'"    '$nic':"
        yaml+=$'\n'"      dhcp4: false"
        yaml+=$'\n'"      addresses: [$cidr]"
        if [[ -n "$gw" ]]; then
          yaml+=$'\n'"      routes:"$'\n'"        - to: 0.0.0.0/0"$'\n'"          via: $gw"
        fi
        [[ -n "$dns" ]] && yaml+=$'\n'"      nameservers:"$'\n'"        addresses: [$dns]"
      done
      local nf="/etc/netplan/99-linux-init.yaml"
      validate_netplan "$yaml" || { err "Netplan 校验失败，未修改配置"; return 1; }
      backup_file "$nf" || return 1
      write_file "$nf" 600 <<< "$yaml" || return 1
      ;;
    nmcli)
      for entry in "${NIC_PLAN[@]}"; do
        IFS='|' read -r nic cidr gw dns <<< "$entry"
        con="$(nmcli -g GENERAL.CON-UUID device show "$nic")" || return 1
        if [[ -z "$con" || "$con" == -- ]]; then
          con="$(nmcli -g connection.uuid connection show id "linux-init-$nic" 2>/dev/null || true)"
        fi
        local never=yes
        [[ -n "$gw" ]] && never=no
        if [[ -n "$con" && "$con" != -- ]]; then
          (umask 077; mkdir -p "$BACKUP_DIR" && nmcli connection show uuid "$con" > "$BACKUP_DIR/$nic.nmcli") || return 1
          run_cmd nmcli connection modify uuid "$con" ipv4.method manual ipv4.addresses "$cidr" \
            ipv4.gateway "$gw" ipv4.never-default "$never" ipv4.dns "$dns" || return 1
        else
          # 新连接禁止自动激活，避免 NetworkManager 立刻切换线路。
          run_cmd nmcli connection add type ethernet ifname "$nic" con-name "linux-init-$nic" \
            connection.autoconnect no ipv4.method manual ipv4.addresses "$cidr" ipv4.gateway "$gw" \
            ipv4.never-default "$never" ipv4.dns "$dns" || return 1
          warn "新连接已暂存，确认后运行 nmcli con up linux-init-$nic 并设置 connection.autoconnect yes"
        fi
      done
      ;;
    ifcfg)
      local f
      for entry in ${NIC_PLAN[@]+"${NIC_PLAN[@]}"}; do
        IFS='|' read -r nic cidr gw dns <<< "$entry"
        ip="${cidr%%/*}"; plen="${cidr#*/}"
        f="/etc/sysconfig/network-scripts/ifcfg-$nic"
        backup_file "$f" || return 1
        local body="DEVICE=$nic
NAME=$nic
ONBOOT=yes
BOOTPROTO=none
IPADDR=$ip
PREFIX=$plen"
        [[ -n "$gw" ]] && body+=$'\n'"GATEWAY=$gw"
        local d1="${dns%%,*}" d2=""
        [[ "$dns" == *,* ]] && d2="${dns#*,}"
        [[ -n "$d1" ]] && body+=$'\n'"DNS1=$d1"
        [[ -n "$d2" ]] && body+=$'\n'"DNS2=$d2"
        append_block "$f" "$body" || return 1
      done
      ;;
    ifupdown)
      local body="" mask
      grep -Eq '^[[:space:]]*source(-directory)?[[:space:]]+(/etc/network/)?interfaces\.d(/|\*|$)' /etc/network/interfaces || {
        err "/etc/network/interfaces 未引入 interfaces.d，拒绝写入无效配置"; return 1
      }
      mkdir -p /etc/network/interfaces.d && backup_file /etc/network/interfaces.d/linux-init || return 1
      for entry in ${NIC_PLAN[@]+"${NIC_PLAN[@]}"}; do
        IFS='|' read -r nic cidr gw dns <<< "$entry"
        ip="${cidr%%/*}"; plen="${cidr#*/}"
        if awk -v n="$nic" '$1=="iface" && $2==n && $3=="inet"{found=1} END{exit !found}' /etc/network/interfaces; then
          err "$nic 已在 /etc/network/interfaces 配置，请先解决冲突"; return 1
        fi
        mask="$(prefix_to_mask "$plen")"
        body+="auto $nic"$'\n'"iface $nic inet static"$'\n'"    address $ip"$'\n'"    netmask $mask"$'\n'
        [[ -n "$gw" ]] && body+="    gateway $gw"$'\n'
        body+="    dns-nameservers ${dns//,/ }"$'\n'
      done
      append_block /etc/network/interfaces.d/linux-init "${body%$'\n'}" || return 1
      ;;
  esac
  if [[ ${#NIC_PLAN[@]} -gt 0 ]]; then
    state_set INFO_NET "$(printf '%s ' ${NIC_PLAN[@]+"${NIC_PLAN[@]}"} | tr '|' ' ')"
    ok "网络配置已写入（默认不激活，重启后生效）"
  fi
}
step_5() {
  NIC_PLAN=()
  write_hosts_entries || return 1
  local has_nic_args=0
  [[ ${#ARG_NICS[@]} -gt 0 ]] && has_nic_args=1
  if [[ $ASSUME_YES -eq 1 ]]; then
    if [[ $has_nic_args -eq 0 ]]; then info "未指定 --nic，跳过网卡配置"; return 0; fi
    local spec
    for spec in ${ARG_NICS[@]+"${ARG_NICS[@]}"}; do parse_nic_spec "$spec" || return 1; done
    apply_nic_activation 1
    return $?
  fi
  # 交互模式
  if [[ $has_nic_args -eq 0 ]]; then
    render_nic_table
    echo
    info "  a) 配置网卡固定 IP    b) 跳过网卡配置（Hosts 解析已按参数处理）"
    local mode="b"
    read -r -p "$(printf '%s选择 [a/b，默认 b]: %s' "$C_CYAN" "$C_OFF")" mode </dev/tty || mode="b"
    [[ "${mode,,}" != "a" ]] && { info "跳过网卡配置"; if (( ! ${#ARG_HOSTS_ENTRIES[@]} )); then STEP_RESULT=skipped; fi; return 0; }
    render_nic_table
    local sel nic tokens token found n
    read -r -p "$(printf '%s输入要配置的网卡（序号或名称，可多选，如 0 2 或 eth0 ens192）: %s' "$C_CYAN" "$C_OFF")" sel </dev/tty || return 0
    [[ -z "$sel" ]] && { info "跳过网卡配置"; if (( ! ${#ARG_HOSTS_ENTRIES[@]} )); then STEP_RESULT=skipped; fi; return 0; }
    read -ra tokens <<< "$sel"
    local -a selected_nics=()
    local -a all_nics; mapfile -t all_nics < <(list_nics)
    for token in ${tokens[@]+"${tokens[@]}"}; do
      token="${token//[[:space:]]/}"
      [[ -z "$token" ]] && continue
      if [[ "$token" =~ ^(0|[1-9][0-9]{0,3})$ ]] && [[ "$token" -lt ${#all_nics[@]} ]]; then
        selected_nics+=("${all_nics[$token]}")
      else
        found=0
        for n in ${all_nics[@]+"${all_nics[@]}"}; do [[ "$n" == "$token" ]] && { selected_nics+=("$n"); found=1; break; }; done
        [[ $found -eq 0 ]] && warn "忽略无效选择: $token"
      fi
    done
    [[ ${#selected_nics[@]} -eq 0 ]] && { warn "未选择任何网卡"; return 0; }
    local first=1 cur_gw gw_in dns_in cidr_in
    cur_gw="$(ip route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="via") print $(i+1); exit}')"
    for nic in ${selected_nics[@]+"${selected_nics[@]}"}; do
      local cur_ip; cur_ip="$(nic_ipv4 "$nic")"
      if [[ $first -eq 1 ]]; then
        read -r -p "$(printf '%s[%s] IP/CIDR (回车=沿用 %s): %s' "$C_CYAN" "$nic" "${cur_ip:--}" "$C_OFF")" cidr_in </dev/tty || return 0
        cidr_in="${cidr_in:-$cur_ip}"
        read -r -p "$(printf '%s[%s] 网关 (回车=沿用 %s，输入 none 不配网关): %s' "$C_CYAN" "$nic" "${cur_gw:--}" "$C_OFF")" gw_in </dev/tty || return 0
        gw_in="${gw_in:-$cur_gw}"
        first=0
      else
        read -r -p "$(printf '%s[%s] IP/CIDR (回车=沿用 %s): %s' "$C_CYAN" "$nic" "${cur_ip:--}" "$C_OFF")" cidr_in </dev/tty || return 0
        cidr_in="${cidr_in:-$cur_ip}"
        read -r -p "$(printf '%s[%s] 网关 (回车=none 不配网关): %s' "$C_CYAN" "$nic" "$C_OFF")" gw_in </dev/tty || return 0
        gw_in="${gw_in:-none}"
      fi
      gw_in="${gw_in%% }"
      if [[ "${gw_in,,}" != "none" && -n "$gw_in" ]]; then valid_ipv4 "$gw_in" || { err "网关非法: $gw_in"; return 1; }; fi
      read -r -p "$(printf '%s[%s] DNS (回车=%s): %s' "$C_CYAN" "$nic" "${ARG_DNS:-223.5.5.5,119.29.29.29}" "$C_OFF")" dns_in </dev/tty || return 0
      dns_in="${dns_in:-${ARG_DNS:-223.5.5.5,119.29.29.29}}"
      [[ "$cidr_in" != */* ]] && { cidr_in="$cidr_in/24"; info "未带掩码位，按 /24 处理: $cidr_in"; }
      valid_cidr "$cidr_in" || { err "CIDR 非法: $cidr_in"; return 1; }
      [[ "${gw_in,,}" == "none" ]] && gw_in=""
      parse_nic_spec "$nic:$cidr_in:${gw_in:-none}:$dns_in" || return 1
    done
    apply_nic_activation 1
    return $?
  fi
  # 交互 + 显式 --nic 参数
  local spec
  for spec in ${ARG_NICS[@]+"${ARG_NICS[@]}"}; do parse_nic_spec "$spec" || return 1; done
  apply_nic_activation 1
}
apply_nic_activation() {  # $1: 是否有计划(1/0)
  [[ "${1:-0}" -eq 1 ]] || return 0
  write_nic_configs || return 1
  [[ ${#NIC_PLAN[@]} -eq 0 ]] && return 0
  [[ $DRY_RUN -eq 1 ]] && return 0
  if (( ! ASSUME_YES )) && confirm "是否立即激活网络配置？（默认否=仅写入，重启后生效，更安全）" n; then
    if [[ "$NET_BACKEND" == netplan ]]; then
      info "netplan try: 120 秒内未确认将尝试回滚"
      if ! run_cmd netplan try --timeout 120; then
        err "激活未确认，恢复磁盘配置。请从控制台核查当前网络"
        restore_file /etc/netplan/99-linux-init.yaml && netplan generate
        return 1
      fi
    elif [[ "$NET_BACKEND" == nmcli ]]; then
      local entry nic cidr gw dns con snic
      snic="$(session_nic 2>/dev/null || true)"
      for entry in ${NIC_PLAN[@]+"${NIC_PLAN[@]}"}; do
        IFS='|' read -r nic cidr gw dns <<< "$entry"
        [[ "$nic" == "$snic" ]] && continue
        con="$(nmcli -g GENERAL.CON-UUID device show "$nic")" || return 1
        if [[ -z "$con" || "$con" == -- ]]; then
          run_cmd nmcli connection up id "linux-init-$nic" || return 1
        else
          run_cmd nmcli connection up uuid "$con" || return 1
        fi
      done
      for entry in ${NIC_PLAN[@]+"${NIC_PLAN[@]}"}; do
        IFS='|' read -r nic cidr gw dns <<< "$entry"
        [[ "$nic" != "$snic" ]] && continue
        danger "激活会话所在网卡 $snic —— 可能断连"
        confirm "确认激活 $snic？" n || { warn "已跳过 $snic（重启后生效）"; continue; }
        con="$(nmcli -g GENERAL.CON-UUID device show "$nic")" || return 1
        if [[ -z "$con" || "$con" == -- ]]; then
          run_cmd nmcli connection up id "linux-init-$nic" || return 1
        else
          run_cmd nmcli connection up uuid "$con" || return 1
        fi
      done
    else
      warn "此后端不自动激活，请通过控制台检查配置后重启"
    fi
  else
    hint_reboot "网卡配置已写入，请核实后重启或手工激活"
  fi
}

# ================================================================ 模块 6: 防火墙 + SELinux
step_6() {
  local svc cur cfg=/etc/selinux/config
  danger "将关闭防火墙，公网端口可能暴露。RHEL 系也会按选项处理 SELinux"
  confirm "确认关闭防火墙？" n || { STEP_RESULT=skipped; return 0; }
  if command -v ufw >/dev/null 2>&1; then
    run_cmd ufw disable || return 1
  fi
  for svc in firewalld nftables; do
    if systemctl is-active --quiet "$svc" || systemctl is-enabled --quiet "$svc" 2>/dev/null; then
      run_cmd systemctl disable --now "$svc" || return 1
    fi
  done
  state_set FIREWALL_KEPT 0
  ok "已处理 ufw / firewalld / nftables，请核对其他过滤规则和云安全组"
  [[ "$OS_FAMILY" == rhel ]] && command -v getenforce >/dev/null 2>&1 || return 0
  cur="$(getenforce)" || return 1
  if (( SELINUX_ENFORCING )) || [[ "$cur" == Disabled ]]; then
    state_set SELINUX_MODE "$cur"
    return 0
  fi
  danger "即将关闭 SELinux 强制访问控制，重启后生效"
  confirm "确认关闭 SELinux？" n || { state_set SELINUX_MODE "$cur"; return 0; }
  state_set SELINUX_ORIG "$cur"
  backup_file "$cfg" || return 1
  if [[ "$OS_ID" =~ ^(rhel|centos|rocky|almalinux|ol)$ && "$OS_VER_MAJOR" =~ ^[1-9][0-9]*$ && "$OS_VER_MAJOR" -ge 9 ]]; then
    command -v grubby >/dev/null || { err "缺少 grubby，未修改 SELinux"; return 1; }
    (umask 077; mkdir -p "$BACKUP_DIR" && grubby --info=ALL > "$BACKUP_DIR/grubby-before.txt") || return 1
    run_cmd grubby --update-kernel=ALL --args=selinux=0 || return 1
  else
    [[ -f "$cfg" ]] && grep -q '^SELINUX=' "$cfg" || return 1
    run_cmd sed -i 's/^SELINUX=.*/SELINUX=disabled/' "$cfg" || return 1
  fi
  hint_reboot "SELinux 已安排在下次启动时关闭"
  if [[ "$cur" == Enforcing ]]; then run_cmd setenforce 0 || return 1; fi
  state_set SELINUX_MODE "Permissive（待重启关闭）"
}

# ================================================================ 模块 7: 内核调优
ensure_limits_block() {  # $1: 是否含 memlock(yes/no)
  local lim="/etc/security/limits.d/99-linux-init.conf" memlock="$1"
  backup_file "$lim" || return 1
  local body="* soft nofile 1048576
* hard nofile 1048576
root soft nofile 1048576
root hard nofile 1048576"
  [[ "$memlock" == "yes" ]] && body+=$'\n'"* soft memlock unlimited
* hard memlock unlimited
root soft memlock unlimited
root hard memlock unlimited"
  append_block "$lim" "$body"
}
step_7() {
  local profile
  case "$ARG_TUNE" in
    off) info "已选择关闭内核调优(--tune off)"; return 0 ;;
    aggressive) profile="aggressive" ;;
    *) profile="mild" ;;
  esac
  local conf="/etc/sysctl.d/99-linux-init.conf" body="" key current min backlog=4096 memlock=no
  local -a settings
  if [[ "$profile" == aggressive ]]; then backlog=16384; memlock=yes; fi
  settings=("net.core.somaxconn $backlog" "net.ipv4.tcp_max_syn_backlog $backlog")
  if [[ "$profile" == aggressive ]]; then
    settings+=("net.core.netdev_max_backlog 16384" "net.core.rmem_max 16777216"
               "net.core.wmem_max 16777216" "fs.inotify.max_user_watches 1048576" "vm.max_map_count 262144")
  fi
  # 不降低现有内核限额，不覆盖临时端口范围和 TIME_WAIT 策略。
  local spec
  for spec in "${settings[@]}"; do
    read -r key min <<< "$spec"
    current="$(sysctl -n "$key" 2>/dev/null)" || continue
    [[ "$current" =~ ^[0-9]+$ ]] || continue
    (( current >= min )) && min="$current"
    body+="$key = $min"$'\n'
  done
  if ! sysctl -n net.ipv4.tcp_available_congestion_control | grep -qw bbr; then
    run_cmd modprobe tcp_bbr || warn "内核可能不支持 BBR"
  fi
  if sysctl -n net.ipv4.tcp_available_congestion_control | grep -qw bbr; then
    body+=$'net.core.default_qdisc = fq\nnet.ipv4.tcp_congestion_control = bbr\n'
  else
    warn "BBR 不可用，保留原拥塞控制"
  fi
  [[ "$profile" == aggressive ]] && body+=$'vm.swappiness = 10\n'
  backup_file "$conf" && append_block "$conf" "${body%$'\n'}" || return 1
  run_cmd sysctl -p "$conf" || { err "部分内核参数未生效"; return 1; }
  ensure_limits_block "$memlock" || return 1
  state_set INFO_TUNE "$profile"
  ok "内核调优已应用（$profile 档）"
}

# ================================================================ 模块 8: 常用软件
step_8() {
  local grp="${ARG_TOOLS:-basic}"
  [[ "$grp" == "none" ]] && { info "已选择不安装常用软件(--tools none)"; return 0; }
  if [[ $ASSUME_YES -eq 0 && $ARG_TOOLS_SET -eq 0 ]]; then
    confirm "是否额外安装开发工具组 dev（gcc/make/python3-pip/tmux/tcpdump 等）？" n && grp="dev"
  fi
  local -a basic_pkgs dev_pkgs all=()
  if [[ "$OS_FAMILY" == "debian" ]]; then
    basic_pkgs=(vim wget curl git htop tree jq unzip zip lsof rsync net-tools bash-completion lrzsz sysstat iotop man-db manpages pciutils ca-certificates)
    dev_pkgs=(build-essential dkms python3-pip python3-venv tmux mtr tcpdump strace file dos2unix)
  else
    if [[ "$OS_ID" != fedora ]] && ! rpm -q epel-release >/dev/null 2>&1; then
      run_cmd "$PKG" install -y epel-release || warn "epel-release 安装失败（htop 等可能缺包）"
    fi
    basic_pkgs=(vim-enhanced wget curl git htop tree jq unzip zip lsof rsync net-tools bash-completion lrzsz sysstat iotop man-pages pciutils ca-certificates)
    dev_pkgs=(gcc gcc-c++ make dkms python3-pip tmux mtr tcpdump strace file dos2unix)
  fi
  all=("${basic_pkgs[@]}")
  [[ "$grp" == "dev" ]] && all+=("${dev_pkgs[@]}")
  info "安装软件包（${#all[@]} 个, $grp 组）: ${all[*]}"
  if ! run_cmd "$PKG" install -y ${all[@]+"${all[@]}"}; then
    warn "批量安装失败，改为逐个尽力安装..."
    local p failed=""
    for p in "${all[@]}"; do
      run_cmd "$PKG" install -y "$p" || failed+=" $p"
    done
    [[ -z "$failed" ]] || { err "未安装的包:$failed"; return 1; }
  fi
  ok "常用软件安装完成（$grp 组）"
}

# ================================================================ 模块 9: 用户与 sudo
get_user_password() {
  if [[ -n "${LINUX_INIT_USER_PASSWORD:-}" ]]; then USER_PASSWORD="$LINUX_INIT_USER_PASSWORD"; return 0; fi
  [[ $ASSUME_YES -eq 1 ]] && return 0
  local p1 p2
  while true; do
    IFS= read -rs -p "$(printf '%s请输入 %s 的密码(不回显，直接回车=不设密码): %s' "$C_CYAN" "$TARGET_USER" "$C_OFF")" p1 </dev/tty || return 0
    printf '\n'
    [[ -z "$p1" ]] && { warn "不设置密码（仅密钥登录，本地控制台无法登录）"; return 0; }
    [[ ${#p1} -lt 8 ]] && warn "密码少于 8 位，建议加强"
    IFS= read -rs -p "再次输入确认: " p2 </dev/tty || return 0
    printf '\n'
    if [[ "$p1" == "$p2" ]]; then USER_PASSWORD="$p1"; return 0; fi
    err "两次输入不一致，请重试"
  done
}
read_pubkeys() {
  local line before=${#PUBKEYS[@]}
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
    valid_pubkey "$line" || { err "公钥格式或内容无效"; return 1; }
    PUBKEYS+=("$line")
  done
  (( ${#PUBKEYS[@]} > before )) || { err "未读到可用的公钥"; return 1; }
}
fetch_keys() {
  local host="${ARG_PUBKEY_URL#https://}" ip code file="$VENDOR_TMP/pubkeys"
  host="${host%%/*}"
  url_is_safe "$ARG_PUBKEY_URL" || return 1
  ip="$(getent ahostsv4 "$host" | awk '$2=="STREAM"{print $1; exit}')"
  public_ip "$ip" || { err "公钥域名未解析到可用公网 IPv4"; return 1; }
  code="$(curl -q -fsS --globoff --noproxy '*' --proto '=https' --resolve "$host:443:$ip" \
      --max-time 15 --max-filesize 1048576 -o "$file" -w '%{http_code}' "$ARG_PUBKEY_URL")" || return 1
  [[ "$code" == 200 ]] || { err "公钥下载返回 HTTP $code，拒绝重定向"; return 1; }
  read_pubkeys < "$file"
}
collect_pubkeys() {
  PUBKEYS=()
  local k line
  for k in ${ARG_PUBKEYS[@]+"${ARG_PUBKEYS[@]}"}; do
    valid_pubkey "$k" || { err "无效的 --pubkey"; return 1; }
    PUBKEYS+=("$k")
  done
  if [[ -n "$ARG_PUBKEY_FILE" ]]; then read_pubkeys < "$ARG_PUBKEY_FILE" || return 1; fi
  if [[ -n "$ARG_PUBKEY_URL" ]]; then
    if ! command -v curl >/dev/null; then
      run_cmd "$PKG" install -y curl ca-certificates || return 1
    fi
    fetch_keys || { err "公钥下载或校验失败"; return 1; }
  fi
  if (( ${#PUBKEYS[@]} == 0 && ! ASSUME_YES )); then
    info "请粘贴 SSH 公钥（可多行，每行一条，空行结束）"
    while IFS= read -r line </dev/tty; do
      [[ -n "$line" ]] || break
      if valid_pubkey "$line"; then PUBKEYS+=("$line"); else warn "公钥无效，请重新输入"; fi
    done
  fi
  if (( ${#PUBKEYS[@]} )); then ok "已校验 ${#PUBKEYS[@]} 条公钥"; fi
}
normal_account() {
  local uid shell
  valid_username "$1" || return 1
  uid="$(id -u "$1" 2>/dev/null)" || return 1
  shell="$(getent passwd "$1" | cut -d: -f7)"
  [[ "$uid" =~ ^[0-9]+$ && "$uid" -ge 1000 && "$uid" -ne 65534 &&
     -x "$shell" && "$shell" != */false && "$shell" != */nologin ]]
}
write_authorized_keys() {
  local home
  home="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
  [[ -d "$home" && "$home" == /* && "$home" != / ]] || return 1
  # 以目标用户身份操作用户可写的目录，避免 root 跟随链接。保留既有条目和注释。
  # shellcheck disable=SC2016 # 子 shell 中展开 $1 和临时文件变量。
  printf '%s\n' "${PUBKEYS[@]}" | runuser -u "$TARGET_USER" -- /bin/bash -ec '
    umask 077
    cd -- "$1"
    [[ ! -L .ssh ]]
    mkdir -p .ssh
    chmod 700 .ssh
    cd .ssh
    [[ ! -L authorized_keys && ( ! -e authorized_keys || -f authorized_keys ) ]]
    tmp=$(mktemp .keys.XXXXXX)
    trap "rm -f -- $tmp" EXIT
    old=/dev/null
    if [[ -f authorized_keys ]]; then old=authorized_keys; fi
    awk "FILENAME != \"-\" {print; seen[\$2]=1; next} !seen[\$2]++" "$old" - > "$tmp"
    chmod 600 "$tmp"
    mv -f -- "$tmp" authorized_keys
  ' bash "$home" || { err "写入用户公钥失败"; return 1; }
  if command -v restorecon >/dev/null 2>&1; then restorecon -R "$home/.ssh" || return 1; fi
  ok "已合并公钥到 $home/.ssh/authorized_keys"
}
account_has_keys() {
  local home file uid mode
  normal_account "$1" || return 1
  home="$(getent passwd "$1" | cut -d: -f6)"
  file="$home/.ssh/authorized_keys"
  uid="$(id -u "$1")" || return 1
  [[ -f "$file" && ! -L "$file" && ! -L "$home/.ssh" ]] || return 1
  mode="$(stat -c %a "$home")" || return 1
  (( (8#$mode & 022) == 0 )) || return 1
  [[ "$(stat -c %u:%a "$home/.ssh")" == "$uid:700" && "$(stat -c %u:%a "$file")" == "$uid:600" ]] || return 1
  # 避免仅有注释、私钥、DSA 或带未知限制的条目被当作可用登录方式。
  local line
  while IFS= read -r line || [[ -n "$line" ]]; do
    if valid_pubkey "${line%$'\r'}"; then return 0; fi
  done < <(runuser -u "$1" -- head -c 1048576 -- "$file")
  return 1
}

configure_sudo() {
  local legacy=/etc/sudoers.d/99-linux-init sud="/etc/sudoers.d/99-linux-init-$TARGET_USER"
  local rule="$TARGET_USER ALL=(ALL) NOPASSWD:ALL"
  mkdir -p /etc/sudoers.d || return 1
  backup_file "$sud" || return 1
  if [[ -f "$legacy" ]] && [[ "$(cat "$legacy")" == "$rule" ]]; then
    backup_file "$legacy" && rm -f -- "$legacy" || return 1
  fi
  if (( SUDO_REQUIRE_PASSWORD )); then
    rule="$TARGET_USER ALL=(ALL) PASSWD:ALL"
  fi
  if ! visudo -cf - <<< "$rule" || ! write_file "$sud" 440 <<< "$rule" || ! visudo -c >/dev/null; then
    restore_file "$sud"
    if [[ -f "$BACKUP_DIR$legacy" ]]; then restore_file "$legacy"; fi
    err "sudoers 校验或安装失败"; return 1
  fi
  state_set INFO_SUDO "${rule##* }"
}
step_9() {
  while [[ -z "$TARGET_USER" ]]; do
    (( ! ASSUME_YES )) || { err "必须指定 --user"; return 1; }
    read -r -p "请输入新用户名（回车跳过）: " TARGET_USER </dev/tty || return 1
    [[ -n "$TARGET_USER" ]] || { STEP_RESULT=skipped; return 0; }
    valid_username "$TARGET_USER" || { warn "非法或保留用户名"; TARGET_USER=""; }
  done
  local exists=0
  if id -u "$TARGET_USER" >/dev/null 2>&1; then
    normal_account "$TARGET_USER" || { err "拒绝修改系统账户或不可登录账户"; return 1; }
    exists=1
  fi
  if (( ! ${#PUBKEYS[@]} )); then
    if ! command -v ssh-keygen >/dev/null; then install_keygen || return 1; fi
    collect_pubkeys || return 1
  fi
  get_user_password || return 1
  if [[ -z "$USER_PASSWORD" ]]; then
    if (( SUDO_REQUIRE_PASSWORD )) && ! passwd -S "$TARGET_USER" 2>/dev/null | grep -Eq '^[^ ]+ (P|PS) '; then
      err "sudo 密码模式需要可用的账户密码"; return 1
    fi
    if (( ! ${#PUBKEYS[@]} )) && ! account_has_keys "$TARGET_USER"; then
      err "至少需要密码或可用的 SSH 公钥"; return 1
    fi
  fi
  if (( ! SUDO_REQUIRE_PASSWORD )); then
    danger "将为 $TARGET_USER 配置免密 sudo，等价于授予 root 权限"
    confirm "确认授予免密 sudo？" n || { STEP_RESULT=skipped; return 0; }
  fi
  if ! command -v visudo >/dev/null; then run_cmd "$PKG" install -y sudo || return 1; fi
  if (( ! exists )); then run_cmd useradd -m -s /bin/bash "$TARGET_USER" || return 1; fi
  normal_account "$TARGET_USER" || return 1
  if [[ -n "$USER_PASSWORD" ]]; then
    printf '%s:%s\n' "$TARGET_USER" "$USER_PASSWORD" | chpasswd || { err "设置密码失败"; return 1; }
    USER_PASSWORD=""; unset LINUX_INIT_USER_PASSWORD
  fi
  if (( ${#PUBKEYS[@]} )); then write_authorized_keys || return 1; fi
  run_cmd usermod -aG "$SUDO_GROUP" "$TARGET_USER" && configure_sudo || return 1
  state_set INFO_USER "$TARGET_USER"
  ok "用户与 sudo 已配置: $TARGET_USER"
}

# ================================================================ 模块 10: Docker
docker_preflight() {
  local tool
  command -v docker >/dev/null && return 0
  for tool in podman containerd runc dockerd kubelet; do
    if command -v "$tool" >/dev/null; then
      err "检测到 $tool，自动安装 Docker 可能影响现有容器。请先处理冲突或选择仅安装 1Panel"
      return 1
    fi
  done
  if [[ -e /etc/docker/daemon.json || -e /var/lib/docker || -S /var/run/docker.sock ]]; then
    err "有 Docker 配置或数据但缺少客户端。请先恢复原安装，或选择仅安装 1Panel"
    return 1
  fi
}
docker_fresh_installer() {
  # 上游安装器在新装路径中也会尝试 remove / autoremove。仅使用禁用清理的临时副本。
  awk '
    /^[[:space:]]+uninstall_original_version$/ { print "        :"; skipped++; next }
    { print }
    END { if (skipped!=2) exit 1 }
  ' "$1" > "$2" && bash -n "$2"
}
step_10() {
  if [[ -z "$PROFILE" && "$WITH_PANEL" == 0 ]]; then
    configure_docker
    return $?
  fi
  # 场景安装不改用户组，也不重配已有 Docker。始终检查本机服务。
  local ASSUME_YES=1 TARGET_USER="" DOCKER_HOST=unix:///var/run/docker.sock DOCKER_CONTEXT="" version
  export DOCKER_HOST DOCKER_CONTEXT
  if ! command -v docker >/dev/null 2>&1; then
    configure_docker || return 1
  else
    info "已找到 Docker，保留已有镜像源、容器和配置"
  fi
  if ! version="$(timeout 20 docker version --format '{{.Server.Version}}' 2>/dev/null)" || [[ -z "$version" ]]; then
    err "本机 Docker 服务不可用。请检查 sudo systemctl status docker，恢复后重试"
    return 1
  fi
  if ! timeout 20 docker compose version >/dev/null 2>&1; then
    err "缺少 Docker Compose 插件。请安装 docker-compose-plugin 后重试，或选择只安装面板"
    return 1
  fi
  state_set INFO_DOCKER "$version"
  ok "Docker $version 和 Compose 可用"
}
configure_docker() {
  local vendor rc=0
  vendor="$(resolve_vendor DockerInstallation.sh)" || { err "未找到 vendor/DockerInstallation.sh"; return 1; }
  if ! command -v docker >/dev/null; then
    docker_preflight || return 1
    docker_fresh_installer "$vendor" "$VENDOR_TMP/docker-fresh.sh" || { err "无法确认 Docker 安装脚本的安全安装路径"; return 1; }
    vendor="$VENDOR_TMP/docker-fresh.sh"
  fi
  backup_repos && backup_file /etc/docker/daemon.json || return 1
  command -v jq >/dev/null 2>&1 || run_cmd "$PKG" install -y jq || return 1
  if command -v docker >/dev/null 2>&1; then
    info "检测到已安装 Docker → 仅更换镜像加速器模式（--only-registry）"
    local -a args=(--only-registry)
    [[ -n "$ARG_DOCKER_REGISTRY" ]] && args+=(--source-registry "$ARG_DOCKER_REGISTRY")
    if (( ASSUME_YES )); then
      [[ -n "$ARG_DOCKER_REGISTRY" ]] || args+=(--source-registry docker.1ms.run)
      run_vendor "$vendor" "${args[@]}" --ignore-backup-tips --close-firewall false; rc=$?
    else
      run_vendor "$vendor" "${args[@]}" --close-firewall false; rc=$?
    fi
  elif [[ $ASSUME_YES -eq 1 ]]; then
    local reg="${ARG_DOCKER_REGISTRY:-docker.1ms.run}"
    info "无人值守安装 Docker（CE 源: mirrors.tencent.com/docker-ce，加速器: $reg）"
    run_vendor "$vendor" --source mirrors.tencent.com/docker-ce --source-registry "$reg" \
      --protocol https --install-latest true --close-firewall false --ignore-backup-tips
    rc=$?
  else
    info "即将运行 linuxmirrors Docker 安装脚本（交互模式：自选 Docker CE 源与镜像加速器）"
    warn "提示: 该脚本交互过程会清屏，属正常现象（日志中此处中断不影响执行）"
    run_vendor "$vendor" --close-firewall false; rc=$?
  fi
  [[ $rc -ne 0 ]] && { warn "docker.sh 退出码 $rc"; return 1; }
  run_cmd systemctl enable --now docker || return 1
  if [[ -n "$TARGET_USER" && "${RUN_STATUS[9]:-done}" == "done" ]] && normal_account "$TARGET_USER"; then
    run_cmd usermod -aG docker "$TARGET_USER" || return 1
    danger "docker 组等价 root 权限：$TARGET_USER 已加入（重新登录后生效）"
  fi
  if command -v docker >/dev/null 2>&1; then
    local dver; dver="$(docker version --format '{{.Server.Version}}')" || return 1
    state_set INFO_DOCKER "$dver"
    ok "Docker 版本: $dver"
    if docker compose version >/dev/null 2>&1; then ok "Docker Compose 插件可用"; else warn "Docker Compose 插件不可用"; fi
    if [[ -n "$PROFILE" || "$WITH_PANEL" == 1 ]]; then return 0; fi
    if timeout 90 docker run --rm hello-world >/dev/null 2>&1; then
      ok "hello-world 冒烟测试通过"
    else
      warn "hello-world 拉取失败（可能是镜像源不可用，不阻断）"
    fi
  else
    err "未检测到 Docker Engine"; return 1
  fi
}

# ================================================================ 模块 11: SSH 加固
SSH_FILES=()
SSH_SOCKET=0 SSH_RELOADED=0

ssh_activate() {
  if (( SSH_SOCKET )); then
    # Ubuntu sshd-socket-generator 从 sshd_config 重新生成监听端口。
    systemctl daemon-reload && systemctl restart ssh.socket "$SSH_SVC.service"
  else
    systemctl reload-or-restart "$SSH_SVC.service"
  fi
}
ssh_rollback() {
  local f failed=0
  SSH_TRANSACTION=0
  err "正在恢复修改前的 SSH 配置"
  for f in "${SSH_FILES[@]}"; do restore_file "$f" || failed=1; done
  "$SSHD_BIN" -t || failed=1
  if (( SSH_RELOADED )); then ssh_activate || failed=1; fi
  if (( failed )); then
    danger "SSH 恢复未完成！请保留会话并从 $BACKUP_DIR 检查备份"
  else
    warn "已恢复 SSH 配置。请检查防火墙与 SELinux 的端口放行记录"
  fi
}
ssh_allow_port() {
  local port="$1" zone="" nic status
  if [[ "$(getenforce 2>/dev/null)" == Enforcing ]]; then
    if ! command -v semanage >/dev/null; then
      run_cmd "$PKG" install -y policycoreutils-python-utils || return 1
    fi
    if ! LC_ALL=C semanage port -l | awk -v p="$port" '
      $1=="ssh_port_t" && $2=="tcp" {for(i=3;i<=NF;i++){gsub(/,/,"",$i); if($i==p) ok=1}}
      END{exit !ok}'; then
      run_cmd semanage port -a -t ssh_port_t -p tcp "$port" || return 1
    fi
  fi
  if systemctl is-active --quiet firewalld; then
    nic="$(session_nic || true)"
    if [[ -n "$nic" ]]; then zone="$(firewall-cmd --get-zone-of-interface="$nic" 2>/dev/null)" || zone=""; fi
    [[ -n "$zone" && "$zone" != "no zone" ]] || zone="$(firewall-cmd --get-default-zone)" || return 1
    run_cmd firewall-cmd --zone="$zone" --add-port="$port/tcp" &&
      run_cmd firewall-cmd --zone="$zone" --permanent --add-port="$port/tcp" || return 1
  elif systemctl is-active --quiet nftables; then
    err "检测到独立 nftables 规则。请先在控制台核对规则并手工调整 SSH，避免远程失联"
    return 1
  fi
  if command -v ufw >/dev/null; then
    status="$(LC_ALL=C ufw status)" || return 1
    if [[ "$status" == *"Status: active"* ]]; then run_cmd ufw allow "$port/tcp" || return 1; fi
  fi
}
ssh_effective_ok() {
  local port="$1" user="$2" effective groups client="${SSH_CONNECTION:-127.0.0.1 0 127.0.0.1 22}"
  local src _ local_addr
  read -r src _ local_addr _ <<< "$client"
  effective="$("$SSHD_BIN" -T -C "user=$user,host=$src,addr=$src,laddr=$local_addr,lport=$port")" || return 1
  groups="$(id -Gn "$user")" || return 1
  awk -v p="$port" -v user="$user" -v groups=" $groups " '
    $1=="port" {ports++; if ($2!=p) bad=1}
    $1=="listenaddress" && $2 !~ (":" p "$") {bad=1}
    $1=="permitrootlogin" && $2=="no" {root=1}
    $1=="passwordauthentication" && $2=="no" {pass=1}
    $1=="pubkeyauthentication" && $2=="yes" {key=1}
    $1=="authenticationmethods" && $2=="publickey" {method=1}
    $1=="authorizedkeysfile" {for(i=2;i<=NF;i++) if($i==".ssh/authorized_keys" || $i=="%h/.ssh/authorized_keys") file=1}
    $1=="allowusers" {allow=1; for(i=2;i<=NF;i++) if($i==user || $i=="*") listed=1}
    $1=="denyusers" {for(i=2;i<=NF;i++) if(user!="root" && ($i==user || $i=="*")) bad=1}
    $1=="allowgroups" {ag=1; for(i=2;i<=NF;i++) if(index(groups," " $i " ") || $i=="*") groupok=1}
    $1=="denygroups" {for(i=2;i<=NF;i++) if(user!="root" && (index(groups," " $i " ") || $i=="*")) bad=1}
    END {exit !(ports==1 && !bad && root && pass && key && method && file &&
                (user=="root" || ((!allow || listed) && (!ag || groupok))))}
  ' <<< "$effective"
}
ssh_install_config() {
  local port="$1" f main=/etc/ssh/sshd_config drop=/etc/ssh/sshd_config.d/00-linux-init.conf
  local content="Port $port
PermitRootLogin no
PasswordAuthentication no
PubkeyAuthentication yes
AuthenticationMethods publickey"
  if "$SSHD_BIN" -t -o KbdInteractiveAuthentication=no >/dev/null 2>&1; then
    content+=$'\nKbdInteractiveAuthentication no'
  else
    content+=$'\nChallengeResponseAuthentication no'
  fi
  SSH_FILES=("$main" "$drop")
  for f in /etc/ssh/sshd_config.d/*.conf; do
    [[ -f "$f" && "$f" != "$drop" ]] || continue
    if grep -Eiq '^[[:space:]]*Port[[:space:]=]' "$f"; then SSH_FILES+=("$f"); fi
  done
  for f in "${SSH_FILES[@]}"; do
    [[ ! -L "$f" ]] && backup_file "$f" || return 1
  done
  SSH_TRANSACTION=1
  for f in "${SSH_FILES[@]}"; do
    [[ -f "$f" ]] || continue
    sed -Ei 's/^[[:space:]]*Port([[:space:]=])/# linux-init: Port\1/I' "$f" || return 1
  done
  if grep -Eiq '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/' "$main"; then
    mkdir -p /etc/ssh/sshd_config.d && write_file "$drop" 600 <<< "$content" || return 1
  else
    prepend_block "$main" "$content" || return 1
  fi
  if ! "$SSHD_BIN" -t || ! ssh_effective_ok "$port" "$TARGET_USER" || ! ssh_effective_ok "$port" root; then
    err "sshd 语法或最终配置与预期不符，请检查 Include、Match 和登录限制"; return 1
  fi
  ssh_allow_port "$port" || { err "无法确认 SSH 端口放行"; return 1; }
  SSH_RELOADED=1
  ssh_activate || return 1
  local i
  for ((i=0; i<10; i++)); do
    if ss -H -ltnp "sport = :$port" | grep -Eq '"sshd"|"systemd"'; then
      SSH_TRANSACTION=0
      return 0
    fi
    sleep 0.5
  done
  err "未检测到 SSH 监听 $port"
  return 1
}

step_11() {
  local port="${ARG_SSH_PORT:-22222}" listeners
  if [[ -z "$TARGET_USER" ]] || ! normal_account "$TARGET_USER"; then
    (( ! ASSUME_YES )) && confirm "是否先运行模块 9 配置非 root 用户？" y && run_module 9 || return 1
  fi
  normal_account "$TARGET_USER" || { err "拒绝使用系统用户或不可登录账户"; return 1; }
  if ! account_has_keys "$TARGET_USER"; then
    err "需要有效的 authorized_keys 和正确权限（.ssh 700 / 文件 600）。请先运行模块 9"
    return 1
  fi
  if ! command -v sshd >/dev/null || ! command -v ss >/dev/null; then
    local ip_pkg=iproute
    [[ "$OS_FAMILY" == debian ]] && ip_pkg=iproute2
    run_cmd "$PKG" install -y openssh-server "$ip_pkg" || return 1
    SSHD_BIN="$(command -v sshd)" || return 1
  fi
  SSH_RELOADED=0 SSH_SOCKET=0
  if systemctl is-active --quiet ssh.socket || systemctl is-enabled --quiet ssh.socket 2>/dev/null; then
    SSH_SOCKET=1
    install -d -m 755 /run/sshd || return 1
  fi
  "$SSHD_BIN" -t || { err "原 SSH 配置未通过校验"; return 1; }
  listeners="$(ss -H -ltnp "sport = :$port")" || return 1
  if [[ -n "$listeners" ]] && { ! "$SSHD_BIN" -T | grep -qx "port $port" ||
      grep -Evq '"sshd"|"systemd"' <<< "$listeners"; }; then
    err "端口 $port 已占用，请选择其他端口"; return 1
  fi
  danger "将改为仅密钥登录并禁止 root，务必先放行云安全组 TCP $port，并保留控制台"
  confirm "确认修改 SSH 配置并应用？" n || { STEP_RESULT=skipped; return 0; }
  if ! ssh_install_config "$port"; then
    if (( SSH_TRANSACTION )); then ssh_rollback; fi
    return 1
  fi
  state_set INFO_SSH_PORT "$port"
  state_set INFO_SSH_USER "$TARGET_USER"
  danger "勿关闭当前会话！请新开终端验证 ssh -p $port $TARGET_USER@<本机IP> 和 sudo 权限"
}

# ================================================================ 模块 12: NVIDIA
map_gpu_arch() {  # $1 = 显卡名(小写) → ARCH/MIN_DRV/MODULE_REQ
  local n="$1"
  case "$n" in
    *"rtx pro 6000"*|*"rtx 50"*|*b100*|*b200*|*b300*|*blackwell*) ARCH="blackwell"; MIN_DRV=570; MODULE_REQ="open" ;;
    *h100*|*h200*|*h20*)                                          ARCH="hopper";   MIN_DRV=545; MODULE_REQ="open" ;;
    *"rtx 40"*|*ada*)                                             ARCH="ada";      MIN_DRV=520; MODULE_REQ="either" ;;
    *"rtx 30"*|*a100*|*a800*|*a30*|*a40*|*a16*|*a2)               ARCH="ampere";   MIN_DRV=470; MODULE_REQ="either" ;;
    *"rtx 20"*|*"gtx 16"*)                                        ARCH="turing";   MIN_DRV=440; MODULE_REQ="either" ;;
    *"gtx 10"*|*"gtx 9"*|*maxwell*|*pascal*|*volta*|*v100*|*gp10*|*gm20*|*p100*|*p40*|*p6*|*p4*|*p102*|*p106*)    ARCH="pascal";   MIN_DRV=375; MODULE_REQ="proprietary" ;;
    *)                                                            ARCH="unknown";  MIN_DRV=470; MODULE_REQ="either" ;;
  esac
}
gpu_pretty() {  # 从 lspci 行提取显卡市场名（可移植实现，不依赖 GNU sed 分支）
  local l="$1" n="" re
  # 注意 POSIX 方括号类中反斜杠是字面量：排除 ] 必须写 [^]] 而非 [^\]]
  re='\[([^]]+)\] \[10de:[0-9a-fA-F]{4}\]'
  if [[ "$l" =~ $re ]]; then n="${BASH_REMATCH[1]}"
  else
    re='NVIDIA Corporation ([^\[]+)\['
    [[ "$l" =~ $re ]] || re='NVIDIA ([^\[]+)\['
    [[ "$l" =~ $re ]] && n="${BASH_REMATCH[1]}"
  fi
  n="${n#"${n%%[![:space:]]*}"}"; n="${n%"${n##*[![:space:]]}"}"
  printf '%s' "$n"
}
# NVIDIA Release Notes 对应分支，不依赖小版本兼容模式。
cuda_max_for_driver() {
  local b="$1" pair
  [[ "$b" =~ ^[1-9][0-9]{2}$ ]] || return 1
  for pair in 620:13-5 615:13-4 610:13-3 595:13-2 590:13-1 580:13-0 \
              575:12-9 570:12-8 560:12-6 555:12-5 550:12-4 545:12-3 \
              535:12-2 530:12-1 525:12-0 520:11-8 515:11-7 510:11-6 495:11-5 470:11-4; do
    if (( b >= ${pair%%:*} )); then echo "${pair#*:}"; return 0; fi
  done
  return 1
}
driver_matches() {
  local driver="$1" num
  [[ "$driver" =~ ^nvidia-driver-([1-9][0-9]{2})(-server)?(-open)?$ ]] || return 1
  num="${BASH_REMATCH[1]}"
  (( num >= MIN_DRV )) || return 1
  case "$MODULE_REQ" in
    open) [[ "$driver" == *-open ]] ;;
    proprietary) [[ "$driver" != *-open && "$num" -le 580 ]] ;;
    *) return 0 ;;
  esac
}
nvidia_pick_driver() {
  local devices c
  CHOSEN_DRIVER=""
  if ! command -v ubuntu-drivers >/dev/null; then
    run_cmd apt-get install -y ubuntu-drivers-common || return 1
  fi
  devices="$(ubuntu-drivers devices)" || return 1
  # 只从匹配的驱动中选择，优先使用 Ubuntu 推荐包。
  while read -r c; do
    if driver_matches "$c"; then CHOSEN_DRIVER="$c"; return 0; fi
  done < <(
    awk '/recommended/{for(i=1;i<=NF;i++) if($i~/^nvidia-driver-/) print $i}' <<< "$devices"
    awk '{for(i=1;i<=NF;i++) if($i~/^nvidia-driver-/) print $i}' <<< "$devices" | sort -rVu
  )
  err "无适配驱动，请检查 ubuntu-drivers devices 或指定 --nvidia-driver"
  return 1
}
install_cuda_toolkit() {
  local branch want limit arch url keyring="$VENDOR_TMP/cuda-keyring.deb"
  branch="$(state_get NVIDIA_DRIVER)"
  branch="${branch#nvidia-driver-}"; branch="${branch%%-*}"
  limit="$(cuda_max_for_driver "$branch")" || return 1
  if [[ "$MODULE_REQ" == proprietary && "$limit" == 13-* ]]; then limit=12-9; fi
  want="${ARG_CUDA_VER:-$limit}"; want="${want//./-}"
  if ! dpkg --compare-versions "${want//-/.}" le "${limit//-/.}"; then
    err "CUDA $want 超过当前 GPU / 驱动的自动配置上限 $limit"; return 1
  fi
  if ! apt-cache show "cuda-toolkit-$want" >/dev/null 2>&1; then
    case "$(dpkg --print-architecture)" in
      amd64) arch=x86_64 ;;
      arm64) arch=sbsa ;;
      *) err "未支持该 CUDA 架构"; return 1 ;;
    esac
    url="https://developer.download.nvidia.com/compute/cuda/repos/ubuntu${OS_VER/./}/$arch/cuda-keyring_1.1-1_all.deb"
    run_cmd apt-get install -y ca-certificates curl || return 1
    curl -q -fsS --proto '=https' --retry 2 --max-time 40 "$url" -o "$keyring" || return 1
    [[ "$(dpkg-deb -f "$keyring" Package)" == cuda-keyring ]] || return 1
    run_cmd dpkg -i "$keyring" && run_cmd apt-get update || return 1
  fi
  run_cmd apt-get install -y "cuda-toolkit-$want" || return 1
  state_set INFO_CUDA "$want"
  ok "CUDA Toolkit $want 安装完成"
}
install_nvidia_container_toolkit() {
  local key=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
  local list=/etc/apt/sources.list.d/nvidia-container-toolkit.list
  if ! command -v nvidia-ctk >/dev/null; then
    run_cmd apt-get install -y curl ca-certificates gnupg || return 1
    curl -q -fsS --proto '=https' --max-time 30 https://nvidia.github.io/libnvidia-container/gpgkey \
      -o "$VENDOR_TMP/nvidia.asc" || return 1
    gpg --batch --dearmor -o "$VENDOR_TMP/nvidia.gpg" "$VENDOR_TMP/nvidia.asc" || return 1
    backup_file "$key" && backup_file "$list" || return 1
    write_file "$key" 644 < "$VENDOR_TMP/nvidia.gpg" || return 1
    write_file "$list" 644 <<< "deb [signed-by=$key] https://nvidia.github.io/libnvidia-container/stable/deb/\$(ARCH) /" || return 1
    run_cmd apt-get update && run_cmd apt-get install -y nvidia-container-toolkit || return 1
  fi
  backup_file /etc/docker/daemon.json || return 1
  if ! run_cmd nvidia-ctk runtime configure --runtime=docker || ! run_cmd systemctl restart docker; then
    restore_file /etc/docker/daemon.json && systemctl restart docker
    return 1
  fi
  ok "nvidia-container-toolkit 已配置"
}
nvidia_verify() {  # nvidia-smi 可用后的验证流程（重启后重跑也走这里）
  local gpus drvver
  nvidia-smi || { err "nvidia-smi 执行失败"; return 1; }
  gpus="$(nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null | wc -l)"
  drvver="$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1)"
  [[ "$drvver" =~ ^[0-9]+\. && "$gpus" -gt 0 ]] || return 1
  ok "GPU 数量: $gpus，驱动版本: $drvver"
  state_set INFO_NVIDIA "${drvver:-unknown}（${gpus} 卡）"
  systemctl enable --now nvidia-persistenced >/dev/null 2>&1 || nvidia-smi -pm 1 >/dev/null 2>&1 || warn "持久化模式未启用"
  if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    local branch cv utag tag
    branch="$(printf '%s' "$drvver" | grep -Eo '^[0-9]+' | head -1)"
    cv="$(cuda_max_for_driver "${branch:-580}")"; cv="${cv//-/.}"
    [[ "$cv" =~ ^[0-9]+\.[0-9]+$ ]] && cv="${cv}.0"   # 镜像 tag 为三段式版本号（如 13.0.0）
    utag="ubuntu${OS_VER/./}"
    [[ "$utag" != "ubuntu2004" && "$utag" != "ubuntu2204" && "$utag" != "ubuntu2404" ]] && utag="ubuntu2404"
    tag="nvidia/cuda:${cv}-base-${utag}"
    info "容器 GPU 冒烟测试: docker run --gpus all $tag"
    if timeout 180 docker run --rm --gpus all "$tag" nvidia-smi >/dev/null 2>&1; then
      ok "容器内 GPU 直通正常"
    else
      warn "容器 GPU 冒烟失败（镜像拉取或 toolkit 配置问题，不阻断；可查 docker info | grep -i runtime）"
    fi
  fi
}
step_12() {
  if [[ "$OS_ID" != ubuntu ]]; then
    warn "驱动自动安装仅支持 Ubuntu"; STEP_RESULT=skipped; return 0
  fi
  local gpu_list="" gpu line count=0 device constraint=either min=0 chosen="" installed current
  if command -v lspci >/dev/null; then
    gpu_list="$(LC_ALL=C lspci -nn -d 10de: | grep -iE '\[03[0-9a-f]{2}\]' || true)"
  else
    for device in /sys/bus/pci/devices/*; do
      [[ -r "$device/vendor" && "$(<"$device/vendor")" == 0x10de && "$(<"$device/class")" == 0x03* ]] || continue
      gpu_list+="NVIDIA ${device##*/}"$'\n'
    done
    gpu_list="${gpu_list%$'\n'}"
  fi
  if [[ -z "$gpu_list" ]]; then
    info "未发现 NVIDIA 显示类设备，跳过"; STEP_RESULT=skipped; return 0
  fi
  while IFS= read -r line; do
    count=$((count+1))
    gpu="$(gpu_pretty "$line")"
    map_gpu_arch "${gpu,,}"
    info "GPU $count: ${gpu:-$line} ($ARCH)"
    if [[ "$MODULE_REQ" != either ]]; then
      [[ "$constraint" == either || "$constraint" == "$MODULE_REQ" ]] || { err "混合 GPU 存在冲突的驱动要求"; return 1; }
      constraint="$MODULE_REQ"
    fi
    (( MIN_DRV > min )) && min=$MIN_DRV
  done <<< "$gpu_list"
  MIN_DRV="$min"; MODULE_REQ="$constraint"
  installed="$(state_get NVIDIA_DRIVER)"
  if [[ -n "$installed" && "$FORCE_STEP" != 12 ]]; then
    if nvidia_ready; then
      current="$(nvidia-smi --query-gpu=driver_version --format=csv,noheader | head -1)"
      if [[ "$installed" == "nvidia-driver-${current%%.*}" || "$installed" == "nvidia-driver-${current%%.*}-"* ]]; then
        nvidia_verify || return 1
        if (( WITH_CUDA )) && [[ -z "$(state_get INFO_CUDA)" ]]; then install_cuda_toolkit || return 1; fi
        return 0
      fi
    fi
    if [[ -n "$BOOT_ID" && -n "$(state_get NVIDIA_BOOT_ID)" && "$(state_get NVIDIA_BOOT_ID)" != "$BOOT_ID" ]]; then
      err "重启后驱动仍未通过验证，请检查 nvidia-smi、MOK 或用 --force-step 12 重试"; return 1
    fi
    STEP_RESULT=pending
    hint_reboot "驱动 $installed 尚未生效，重启后重新运行模块 12"
    return 0
  fi
  if command -v mokutil >/dev/null 2>&1 && mokutil --sb-state | grep -qi 'SecureBoot enabled'; then
    warn "Secure Boot 已启用，请按系统提示完成 MOK 注册"
  fi
  if [[ -n "$ARG_NVIDIA_DRIVER" ]]; then
    chosen="nvidia-driver-${ARG_NVIDIA_DRIVER#nvidia-driver-}"
    driver_matches "$chosen" || { err "指定驱动不符合 GPU 的分支或内核模块要求"; return 1; }
  else
    nvidia_pick_driver || return 1
    chosen="$CHOSEN_DRIVER"
  fi
  confirm "安装 $chosen 并锁定此驱动包？" y || { STEP_RESULT=skipped; return 0; }
  # 由 Ubuntu 驱动包处理内核模块，不在软件安装成功前禁用 nouveau。
  run_cmd apt-get install -y "linux-headers-$(uname -r)" "$chosen" || return 1
  run_cmd apt-mark hold "$chosen" || return 1
  state_set NVIDIA_DRIVER "$chosen"
  state_set NVIDIA_BOOT_ID "$BOOT_ID"
  state_set INFO_CUDA ""
  hint_reboot "驱动 $chosen 已安装，重启后执行 bash linux-init.sh 12 完成验证"
  if (( WITH_CUDA )); then install_cuda_toolkit || return 1; fi
  if command -v docker >/dev/null && docker info >/dev/null 2>&1; then
    install_nvidia_container_toolkit || warn "容器 GPU 支持未完成，请检查 Docker 配置"
  fi
  if (( count >= 2 )); then ensure_limits_block yes || return 1; fi
  STEP_RESULT=pending
}
nvidia_ready() { command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi >/dev/null 2>&1; }

# ================================================================ 模块 13: 报告
module_status_char() {
  local id="$1" st
  st="${RUN_STATUS[$id]:-$(state_get "STEP_${id}_STATUS")}"
  case "$st" in
    running) printf '执行中或上次中断' ;;
    done)    printf '%s✅ 完成%s'   "$C_GREEN"  "$C_OFF" ;;
    failed)  printf '%s❌ 失败%s'   "$C_RED"    "$C_OFF" ;;
    skipped) printf '%s⏭ 跳过%s'    "$C_GRAY"   "$C_OFF" ;;
    pending) printf '%s⏸ 待重启验证%s' "$C_YELLOW" "$C_OFF" ;;
    *)       printf '%s○ 未执行%s'  "$C_GRAY"   "$C_OFF" ;;
  esac
}
gen_report() {
  local id dur st
  printf '\n'
  printf '%s╭──────────────────────────────────────────────────────────╮%s\n' "$C_CYAN" "$C_OFF"
  printf '%s│              LinuxInit 初始化汇总报告 v%-14s│%s\n' "$C_CYAN" "$SCRIPT_VERSION" "$C_OFF"
  printf '%s╰──────────────────────────────────────────────────────────╯%s\n' "$C_CYAN" "$C_OFF"
  printf '  系统: %s  内核: %s  虚拟化: %s\n' "${PRETTY_NAME:-$OS_ID}" "$(uname -r)" "$(systemd-detect-virt 2>/dev/null || echo unknown)"
  printf '  日志: %s\n' "$LOG_FILE"
  printf '\n  %-4s %-28s %s\n' "ID" "模块" "状态/耗时"
  printf '  %s\n' "──  ──────────────────────────  ─────────────"
  for id in "${MODULE_ORDER[@]}"; do
    if [[ -n "$PROFILE" && " ${RUN_MODULES[*]} " != *" $id "* ]]; then continue; fi
    dur="$(state_get "STEP_${id}_DUR")"
    st="$(module_status_char "$id")"
    local durs=""
    [[ "$dur" =~ ^(0|[1-9][0-9]{0,8})$ ]] && durs="  ($(printf '%02d:%02d' $((dur/60)) $((dur%60))))"
    printf '  %-4s %-28s %s%s\n' "$id" "${MODULE_NAME[$id]}" "$st" "$durs"
  done
  printf '\n  —— 关键信息 ——\n'
  local h u p tz tn dk nv sel fw ssh_user
  h="$(state_get INFO_HOSTNAME)"; u="$(state_get INFO_USER)"; p="$(state_get INFO_SSH_PORT)"
  tz="$(state_get INFO_TZ)"; tn="$(state_get INFO_TUNE)"; dk="$(state_get INFO_DOCKER)"
  nv="$(state_get INFO_NVIDIA)"; sel="$(state_get SELINUX_MODE)"; fw="$(state_get FIREWALL_KEPT)"
  if [[ -n "$PROFILE" ]]; then
    h="" u="" p="" tn="" nv="" sel=""
    if [[ " ${RUN_MODULES[*]} " != *" 3 "* ]]; then tz=""; fi
    if [[ " ${RUN_MODULES[*]} " != *" 10 "* ]]; then dk=""; fi
  fi
  [[ -n "$h" ]]  && printf '  主机名: %s\n' "$h"
  [[ -n "$tz" ]] && printf '  时区: %s\n' "$tz"
  [[ -n "$tn" ]] && printf '  内核调优: %s 档\n' "$tn"
  ssh_user="$(state_get INFO_SSH_USER)"
  [[ -n "$u" ]] && printf '  用户: %s（sudo 规则 %s）\n' "$u" "$(state_get INFO_SUDO)"
  [[ -n "$p" ]] && printf '  上次 SSH 配置: 端口 %s / 禁 root / 仅密钥登录\n' "$p"
  if [[ -n "$PROFILE" ]]; then
    printf '  本次没有关闭防火墙或修改 SSH。云安全组请在服务商控制台核对。\n'
  else
    case "$fw" in
      1) printf '  防火墙: 保留原配置\n' ;;
      0) printf '  防火墙: 已执行关闭操作，请核查云安全组\n' ;;
      *) printf '  防火墙: 此前没有操作记录\n' ;;
    esac
  fi
  [[ -n "$sel" ]] && printf '  SELinux: %s\n' "$(getenforce 2>/dev/null || echo "$sel")"
  [[ -n "$dk" ]] && printf '  Docker: %s\n' "$dk"
  if [[ -z "$PROFILE" && -n "$(state_get INFO_CUDA)" ]]; then printf '  CUDA Toolkit: %s\n' "$(state_get INFO_CUDA)"; fi
  [[ -n "$nv" ]] && printf '  NVIDIA: %s\n' "$nv"
  if [[ -n "${RUN_STATUS[14]:-}" || ( -z "$PROFILE" && -n "$(state_get INFO_PANEL_VERSION)" ) ]]; then
    if (( PANEL_FRESH )); then printf '  本次安装 1Panel %s · TCP %s\n' "$PANEL_VERSION" "$PANEL_PORT"; fi
    printf '  1Panel 查看入口  sudo 1pctl user-info    重置密码  sudo 1pctl update password\n'
  fi
  # 重启提醒
  local hn hn_v
  hn="$(state_get REBOOT_HINT_N 2>/dev/null || echo 0)"
  [[ "$hn" =~ ^[1-9][0-9]{0,2}$ ]] || hn=0
  if (( hn > 0 )); then
    printf '\n  %s—— 需要重启的事项 ——%s\n' "$C_YELLOW" "$C_OFF"
    for (( hn_v = 1; hn_v <= hn; hn_v++ )); do
      printf '  %d. %s\n' "$hn_v" "$(state_get "REBOOT_HINT_${hn_v}")"
    done
  fi
  if [[ -n "$ssh_user" && -n "$p" ]]; then
    printf '\n  %s—— 退出前自测清单（请勿先关闭当前会话）——%s\n' "$C_GREEN" "$C_OFF"
    printf '  1. 新开终端: ssh -p %s %s@<本机IP>   ← 密钥登录\n' "$p" "$ssh_user"
    printf '  2. 确认 sudo 可用\n'
    printf '  3. 确认 22 端口 / root / 密码登录均被拒绝\n'
    printf '  4. 全部通过后再退出当前会话\n'
  fi
  printf '\n'
}
step_13() {
  RUN_STATUS[13]="done"
  local report
  report="$(gen_report)" || return 1
  printf '%s\n' "$report"
  if (( PANEL_FRESH )); then
    panel_display "$PANEL_LOGIN_ENTRY" "$PANEL_LOGIN_PASSWORD"
    PANEL_LOGIN_ENTRY="" PANEL_LOGIN_PASSWORD=""
  fi
  write_file "$REPORT_FILE" 600 <<< "$report" || return 1
  ok "报告已存档: $REPORT_FILE"
  [[ $DRY_RUN -eq 1 ]] && return 0
  local hn; hn="$(state_get REBOOT_HINT_N 2>/dev/null || echo 0)"
  [[ "$hn" =~ ^[1-9][0-9]{0,2}$ ]] || hn=0
  if (( ${#FAILED_MODULES[@]} > 0 )); then
    warn "有模块失败，不会自动重启"; return 0
  fi
  if (( hn > 0 && REBOOT_THIS_RUN )); then
    if [[ $REBOOT_AUTO -eq 1 ]]; then
      warn "--reboot 指定：5 秒后重启（Ctrl+C 取消）..."
      sleep 5
      run_cmd systemctl reboot || run_cmd reboot
    elif [[ $ASSUME_YES -eq 1 ]]; then
      info "无人值守模式默认不自动重启（如需自动重启请加 --reboot）；请稍后手动重启使配置生效"
    elif confirm "是否立即重启？（推荐：网络/NVIDIA/内核变更需重启生效）" n; then
      warn "5 秒后重启（Ctrl+C 取消）..."
      sleep 5
      run_cmd systemctl reboot || run_cmd reboot
    else
      info "稍后请手动重启以使全部配置生效"
    fi
  fi
}

# ================================================================ 预检
precheck() {
  [[ $EUID -eq 0 ]] || die 10 "请以 root 身份运行（su root 或 sudo -i 后执行）"
  command -v systemctl >/dev/null 2>&1 || die 11 "未检测到 systemd：不支持的运行环境（容器内请直接使用宿主机）"
  local virt; virt="$(systemd-detect-virt 2>/dev/null || echo none)"
  case "$virt" in
    docker|lxc|lxc-libvirt|containerd|podman|systemd-nspawn) die 11 "检测到容器环境($virt)：初始化脚本不适用于容器内部" ;;
    wsl|wsl2) warn "检测到 WSL：systemd 服务/NVIDIA 等功能可能受限" ;;
  esac
  [[ -d /run/systemd/system && ! -e /.dockerenv && ! -e /run/.containerenv ]] ||
    die 11 "需要正在运行的 systemd 宿主机，容器内可用 --dry-run"
  # 先加锁再初始化日志和状态。离线模块不依赖任何外部镜像站。
  command -v flock >/dev/null || die 12 "缺少 flock，请安装 util-linux"
  mkdir -p -- "${LOCK_FILE%/*}" || die 12 "无法创建锁目录"
  exec 200>>"$LOCK_FILE" || die 12 "无法创建运行锁"
  flock -n 200 || die 12 "已有 LinuxInit 实例在运行"
  # 磁盘
  local avail_gb; avail_gb="$(df -BG / 2>/dev/null | awk 'NR==2{print int($4)}')"
  [[ -n "$avail_gb" && "$avail_gb" -lt 2 ]] && warn "根分区剩余 ${avail_gb}GB < 2GB，安装/更新可能失败"
}

init_runtime() {
  precheck
  state_init || die 12 "无法初始化状态文件"
  (umask 077; mkdir -p "$LOG_DIR" && touch "$LOG_FILE") || die 12 "无法创建日志"
  VENDOR_TMP="$(mktemp -d /tmp/linux-init-vendor.XXXXXX)" || die 12 "无法创建工作目录"
  trap cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM HUP
  exec > >(tee -a "$LOG_FILE" 200>&-) 2>&1
  info "日志: $LOG_FILE"
  if [[ -n "$BOOT_ID" && "$(state_get BOOT_ID)" != "$BOOT_ID" ]]; then
    state_set REBOOT_HINT_N 0
    state_set BOOT_ID "$BOOT_ID"
  fi
  export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a
}

# ================================================================ 主菜单
menu_status_line() {
  local id="$1"
  if [[ "$id" == "12" ]]; then
    local st; st="$(state_get STEP_12_STATUS)"
    if command -v lspci >/dev/null 2>&1 && [[ -z "$(lspci -nn -d 10de: 2>/dev/null)" ]]; then
      printf '%s— 无 GPU（自动跳过）%s' "$C_GRAY" "$C_OFF"; return
    fi
    if [[ "$st" == pending ]]; then
      printf '%s⏸ 待重启验证%s' "$C_YELLOW" "$C_OFF"; return
    fi
  fi
  module_status_char "$id"
}

# ================================================================ 模块调度
declare -A RUN_STATUS=()
skip_module() {
  local id="$1"
  printf '  ⏭ 模块 %s（%s）跳过：%s\n' "$id" "${MODULE_NAME[$id]}" "${2:-按参数}"
  RUN_STATUS[$id]=skipped
  # 此次未选中不应清除先前的完成、失败或待验证记录。
  if [[ -z "$(state_get "STEP_${id}_STATUS")" ]]; then state_set "STEP_${id}_STATUS" skipped; fi
}
module_should_skip() {
  local id="$1"
  case "$id" in
    1)  [[ $SKIP_MIRRORS -eq 1 ]] ;;
    2)  [[ $SKIP_UPDATE -eq 1 ]] ;;
    3)  [[ $SKIP_TIME -eq 1 ]] ;;
    4)  [[ $ASSUME_YES -eq 1 && -z "$ARG_HOSTNAME" ]] ;;
    5)  [[ $ASSUME_YES -eq 1 && ${#ARG_NICS[@]} -eq 0 && ${#ARG_HOSTS_ENTRIES[@]} -eq 0 ]] ;;
    6)  [[ "$KEEP_FIREWALL" == 1 ]] ;;
    7)  [[ "$ARG_TUNE" == "off" ]] ;;
    8)  [[ "${ARG_TOOLS:-basic}" == "none" ]] ;;
    9)  [[ $SKIP_USER -eq 1 ]] ;;
    10) [[ $WITH_DOCKER -eq 0 ]] ;;
    11) [[ $SKIP_SSH -eq 1 ]] ;;
    12) [[ $WITH_NVIDIA -eq 0 ]] ;;
    *)  return 1 ;;
  esac
}
print_module_head() {
  local id="$1"
  printf '\n%s┌─▶ 模块 %s · %s%s\n' "$C_CYAN$C_BOLD" "$id" "${MODULE_NAME[$id]}" "$C_OFF"
  hr
}
already_done() {
  [[ "$1" != 14 ]] || return 1
  if [[ "$1" == 10 && ( -n "$PROFILE" || "$WITH_PANEL" == 1 ) ]]; then return 1; fi
  [[ "$1" != 13 && "$FORCE_STEP" != "$1" && "$(state_get "STEP_$1_STATUS")" == "done" ]] || return 1
  if [[ "$1" == 12 && "$WITH_CUDA" == 1 && -z "$(state_get INFO_CUDA)" ]]; then return 1; fi
  return 0
}

run_module() {
  local id="$1" rc=0 t0 dur STEP_RESULT="done"
  if module_should_skip "$id"; then
    if [[ "$id" == 6 ]]; then state_set FIREWALL_KEPT 1; fi
    skip_module "$id"; return 0
  fi
  if already_done "$id"; then
    info "模块 $id 已完成（--force-step $id 可重跑）"
    return 0
  fi
  if [[ "$id" == 11 && "${RUN_STATUS[9]:-done}" != "done" ]]; then
    skip_module "$id" "用户模块未成功，保留 SSH 原配置"; return 0
  fi
  print_module_head "$id"
  t0=$SECONDS
  state_set "STEP_${id}_STATUS" running
  "step_$id" || rc=$?
  dur=$((SECONDS - t0))
  if (( rc != 0 )); then
    STEP_RESULT=failed
    FAILED_MODULES+=("$id")
  fi
  RUN_STATUS[$id]="$STEP_RESULT"
  state_set "STEP_${id}_STATUS" "$STEP_RESULT"
  state_set "STEP_${id}_DUR" "$dur"
  printf '  ■ 模块 %s %s（耗时 %02d:%02d）\n' "$id" "$(module_status_char "$id")" $((dur / 60)) $((dur % 60))
  return "$rc"
}

# 预演只读取参数和已有状态，不调用任何安装、写入、提权或服务管理函数。
preview_module() {
  local id="$1" action=""
  if [[ "$id" != 6 ]] && module_should_skip "$id"; then info "[dry-run] 跳过 $id ${MODULE_NAME[$id]}"; return; fi
  if [[ "$id" != 6 || "$KEEP_FIREWALL" == 0 ]] && already_done "$id"; then info "[dry-run] 模块 $id 已完成，跳过"; return; fi
  case "$id" in
    1) action="LinuxMirrors HTTPS ${ARG_MIRROR:-mirrors.aliyun.com}" ;;
    2) action="刷新索引并更新软件（apt-get dist-upgrade 或 dnf/yum upgrade）" ;;
    3) action="${ARG_TIMEZONE:-Asia/Shanghai}，安装并重启 chrony" ;;
    4) action="${ARG_HOSTNAME:-交互输入}，同步 /etc/hosts" ;;
    5) action="写入 ${#ARG_HOSTS_ENTRIES[@]} 条 Hosts，网卡 ${ARG_NICS[*]:-无}，不自动激活" ;;
    6) if (( KEEP_FIREWALL )); then action="保留防火墙和 SELinux"
       else action="关闭防火墙"; (( SELINUX_ENFORCING )) || action+="，RHEL 系关闭 SELinux"; fi ;;
    7) action="仅应用 99-linux-init.conf（$ARG_TUNE）" ;;
    8) action="${ARG_TOOLS:-basic} 组" ;;
    9) action="${TARGET_USER:-需指定用户}，合并公钥，sudo "
       if (( SUDO_REQUIRE_PASSWORD )); then action+="需要密码"; else action+="NOPASSWD 免密"; fi ;;
    10) if [[ -n "$PROFILE" || "$WITH_PANEL" == 1 ]]; then action="$(docker_plan)"
        else action="安装或配置 Docker，镜像加速器 ${ARG_DOCKER_REGISTRY:-docker.1ms.run}"; fi ;;
    14) action="$(panel_plan)" ;;
    11) action="验证账户及公钥、放行 TCP ${ARG_SSH_PORT:-22222}、禁 root、仅密钥，校验并应用" ;;
    12) if [[ -n "$OS_ID" && "$OS_ID" != ubuntu ]]; then action="仅 Ubuntu 支持，跳过"
        else
          action="Ubuntu 检测显卡并选择驱动 ${ARG_NVIDIA_DRIVER:-自动}"
          (( ! WITH_CUDA )) || action+="，CUDA ${ARG_CUDA_VER:-自动}"
        fi ;;
    13) action="汇总状态"; (( ! REBOOT_AUTO )) || action+="，本轮有重启事项且无失败时重启" ;;
  esac
  printf '[dry-run] %2d %-18s %s\n' "$id" "${MODULE_NAME[$id]}" "$action"
}

# ================================================================ 用法
usage() {
  cat <<EOF
LinuxInit —— Linux 新装系统通用初始化脚本 v$SCRIPT_VERSION（需求文档 $REQ_DOC_VERSION）

用法: bash linux-init.sh [模块ID...] [选项]    （无参数 = 交互主菜单）

模块ID: 1=换源 2=更新 3=时区 4=主机名 5=网络 6=防火墙 7=调优 8=软件 9=用户 10=Docker 11=SSH 12=NVIDIA 13=报告 14=1Panel
        单独执行: linux-init.sh 11      多选: linux-init.sh 1 2 3      全部: --all

新手部署
      --check               只读检查系统、容量与服务，不安装
      --profile <场景>      panel 面板和 Docker，panel-only 只装面板，docker 只装 Docker
                            core 时区与工具，web 基础环境 + Docker + 1Panel
      --with-1panel         追加模块 14，单独使用只装面板，搭配 --with-docker 可加 Docker
      --panel-port <端口>   默认从 10086 起找空闲端口，允许 1024–65535
      --panel-user <账号>   默认 paneladmin，3–30 位字母、数字和下划线
      --panel-allow-ip <IP> 在已启用的 UFW 或 firewalld 中追加允许一个 IPv4
      --panel-package <包>  本地 1Panel $PANEL_VERSION 官方 tar.gz，校验 SHA256
      无终端安装请设置 LINUX_INIT_PANEL_PASSWORD，勿通过参数传入密码。
      指定面板参数会选择 14。含面板时保留防火墙和 SELinux，已有面板不覆盖。

运行控制
  -y, --yes                 无人值守（无模块、场景或面板参数时等价 --all）
      --all                 全量初始化（1Panel 仍需明确选择）
      --dry-run             只读预演，不提权、不联网、不落盘（按无人值守默认值）
      --force-step <ID>     强制重跑指定模块（配合断点续跑）
      --force               未识别的 Linux 发行版按 Debian 系尝试
      --reboot              结束后自动重启
      --lang <zh|en>        输出语言（v1 仅 zh，en 为 backlog）

模块跳过
      --skip-mirrors        跳过换源（模块1）
      --skip-update         跳过系统更新（模块2）
      --skip-time           跳过时区时间（模块3）
      --keep-firewall       跳过模块 6，保留防火墙和 SELinux（默认关闭）
      --selinux-enforcing   保留 SELinux enforcing（RedHat 系；默认关闭，D6）
      --tune off|aggressive 内核调优关闭 / 激进档（模块7，默认温和档）
      --tools basic|dev|none    常用软件组（模块8，默认 basic）
      --skip-user           跳过创建用户（模块9；则模块11须一并 --skip-ssh）
      --skip-ssh            跳过 SSH 加固（模块11）
      --with-docker         安装/配置 Docker（模块10，默认跳过）
      --with-nvidia         安装 NVIDIA 驱动（模块12，默认跳过；无显卡自动跳过）
      --with-cuda[=<ver>]   启用驱动和 CUDA Toolkit，按驱动分支与 GPU 选版本

关键配置
      --hostname <NAME>     设置主机名（模块4；不给则跳过，RFC 1123 校验）
      --nic "<网卡>:<CIDR>:<网关|none>[:<DNS>]"   网卡固定 IP（模块5，可重复=多网卡）
                            例: --nic "eth0:192.168.1.10/24:192.168.1.1:223.5.5.5,119.29.29.29"
                                --nic "eth1:10.0.0.5/24:none"
      --hosts-entry "<IP> <主机名>"   /etc/hosts 解析条目（模块5，可重复）
      --dns <IP[,IP]>       全局 DNS（默认 223.5.5.5,119.29.29.29）
      --timezone <TZ>       时区（默认 Asia/Shanghai）
      --user <NAME>         新用户名
      --sudo-require-password   新用户 sudo 需要密码（默认 NOPASSWD 免密，D3）
      --pubkey "<公钥>"     直接给定公钥（可重复）
      --pubkey-file <PATH>  从本地文件读公钥
      --pubkey-url <URL>    从 https URL 拉取公钥（拒绝内网/保留地址）
      --ssh-port <N>        新 SSH 端口（默认 22222，1024-65535）
      --mirror <域名>       换源镜像站（默认 mirrors.aliyun.com）
      --docker-registry <域名>  Docker 镜像加速器（默认 docker.1ms.run）
      --nvidia-driver <分支>    手动指定驱动分支（如 580-open；缺省自动选型）
      --strict-mirror       换源失败即终止（默认仅警告）

凭据传入（不提供命令行密码参数）
  LINUX_INIT_USER_PASSWORD   系统账户密码
  LINUX_INIT_PANEL_PASSWORD  独立面板密码，12–30 位，含大小写字母及数字，可用符号 _!@%,.
                             有终端时留空将生成随机密码并直接在终端显示

更多文档: 需求文档.md / README.md
EOF
}

# ================================================================ 参数解析
parse_args() {
  local value
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --profile|--panel-port|--panel-user|--panel-allow-ip|--panel-package|--force-step|--lang|--tune|--tools|--hostname|--nic|--hosts-entry|--dns|--timezone|--user|--pubkey|--pubkey-file|--pubkey-url|--ssh-port|--mirror|--docker-registry|--nvidia-driver)
        value="${2:-}"
        [[ -n "$value" && "$value" != -* && "$value" != *$'\n'* && "$value" != *$'\r'* ]] ||
          die 13 "$1 缺少有效参数（--help 查看用法）" ;;
    esac
    case "$1" in
      -y|--yes) ASSUME_YES=1 ;;
      --all) ARG_ALL=1 ;;
      --check) CHECK_ONLY=1 ;;
      --profile) [[ -z "$PROFILE" ]] || die 13 "只能选择一个场景"; PROFILE="$2"; shift ;;
      --with-1panel) WITH_PANEL=1 ;;
      --panel-password|--panel-password=*) die 13 "请使用 LINUX_INIT_PANEL_PASSWORD，不要通过命令行传入密码" ;;
      --panel-port) WITH_PANEL=1; PANEL_PORT="$2"; shift ;;
      --panel-user) WITH_PANEL=1; PANEL_USER="$2"; shift ;;
      --panel-allow-ip) WITH_PANEL=1; PANEL_ALLOW_IP="$2"; shift ;;
      --panel-package) WITH_PANEL=1; PANEL_PACKAGE="$2"; shift ;;
      --dry-run) DRY_RUN=1 ;;
      --force) FORCE=1 ;;
      --reboot) REBOOT_AUTO=1 ;;
      -V|--version) SHOW_VERSION=1 ;;
      -h|--help) SHOW_HELP=1 ;;
      --force-step) FORCE_STEP="$2"; shift ;;
      --lang) [[ "$2" == zh ]] || die 13 "目前仅支持 --lang zh"; shift ;;
      --skip-mirrors) SKIP_MIRRORS=1 ;;
      --skip-update) SKIP_UPDATE=1 ;;
      --skip-time) SKIP_TIME=1 ;;
      --keep-firewall) KEEP_FIREWALL=1 ;;
      --selinux-enforcing) SELINUX_ENFORCING=1 ;;
      --tune) ARG_TUNE="$2"; shift ;;
      --tune=*) ARG_TUNE="${1#*=}" ;;
      --tools) ARG_TOOLS="$2"; ARG_TOOLS_SET=1; shift ;;
      --skip-user) SKIP_USER=1 ;;
      --skip-ssh) SKIP_SSH=1 ;;
      --with-docker) WITH_DOCKER=1 ;;
      --with-nvidia) WITH_NVIDIA=1 ;;
      --with-cuda) WITH_CUDA=1 ;;
      --with-cuda=) die 13 "缺少 CUDA 版本" ;;
      --with-cuda=*) WITH_CUDA=1; ARG_CUDA_VER="${1#*=}" ;;
      --hostname) ARG_HOSTNAME="$2"; shift ;;
      --nic) ARG_NICS+=("$2"); shift ;;
      --hosts-entry) ARG_HOSTS_ENTRIES+=("$2"); shift ;;
      --dns) ARG_DNS="$2"; shift ;;
      --timezone) ARG_TIMEZONE="$2"; shift ;;
      --user) TARGET_USER="$2"; shift ;;
      --sudo-require-password) SUDO_REQUIRE_PASSWORD=1 ;;
      --pubkey) ARG_PUBKEYS+=("$2"); shift ;;
      --pubkey-file) ARG_PUBKEY_FILE="$2"; shift ;;
      --pubkey-url) ARG_PUBKEY_URL="$2"; shift ;;
      --ssh-port) ARG_SSH_PORT="$2"; shift ;;
      --mirror) ARG_MIRROR="$2"; shift ;;
      --docker-registry) ARG_DOCKER_REGISTRY="$2"; shift ;;
      --nvidia-driver) ARG_NVIDIA_DRIVER="$2"; shift ;;
      --strict-mirror) STRICT_MIRROR=1 ;;
      --) shift; while [[ $# -gt 0 ]]; do parse_positional "$1"; shift; done; break ;;
      -*) die 13 "未知参数: $1（--help 查看用法）" ;;
      *) parse_positional "$1" ;;
    esac
    shift
  done
  [[ -z "$TARGET_USER" ]] || valid_username "$TARGET_USER" || die 13 "非法或保留用户名"
  [[ -z "$ARG_SSH_PORT" ]] || valid_port "$ARG_SSH_PORT" || die 13 "--ssh-port 必须在 1024 到 65535 之间"
  [[ -z "$ARG_HOSTNAME" ]] || { valid_hostname "$ARG_HOSTNAME" && (( ${#ARG_HOSTNAME} <= 64 )); } || die 13 "非法主机名（最长 64 字节）"
  [[ -z "$FORCE_STEP" || "$FORCE_STEP" =~ ^([1-9]|1[0-4])$ ]] || die 13 "无效 --force-step"
  [[ -z "$ARG_DNS" ]] || valid_dns "$ARG_DNS" || die 13 "无效 --dns"
  [[ -z "$ARG_TIMEZONE" || ( "$ARG_TIMEZONE" =~ ^[[:alnum:]_+-]+(/[[:alnum:]_+-]+)*$ && -f "/usr/share/zoneinfo/$ARG_TIMEZONE" ) ]] || die 13 "无效 --timezone"
  [[ -z "$ARG_PUBKEY_URL" ]] || url_is_safe "$ARG_PUBKEY_URL" || die 13 "--pubkey-url 需使用公网 HTTPS 域名"
  [[ -z "$ARG_PUBKEY_FILE" || ( -f "$ARG_PUBKEY_FILE" && -r "$ARG_PUBKEY_FILE" ) ]] || die 13 "公钥文件不可读"
  for value in "$ARG_DOCKER_REGISTRY" "$ARG_MIRROR"; do
    [[ -z "$value" ]] || valid_hostname "$value" || die 13 "镜像地址请填写域名"
  done
  for value in ${ARG_HOSTS_ENTRIES[@]+"${ARG_HOSTS_ENTRIES[@]}"}; do valid_hosts_entry "$value" || die 13 "非法 --hosts-entry"; done
  NIC_PLAN=()
  for value in ${ARG_NICS[@]+"${ARG_NICS[@]}"}; do parse_nic_spec "$value" || die 13 "非法 --nic"; done
  [[ -z "$ARG_NVIDIA_DRIVER" || "$ARG_NVIDIA_DRIVER" =~ ^(nvidia-driver-)?[1-9][0-9]{2}(-server)?(-open)?$ ]] || die 13 "非法驱动分支"
  [[ -z "$ARG_CUDA_VER" || "$ARG_CUDA_VER" =~ ^(11|12|13)[.-][0-9]+$ ]] || die 13 "无效 CUDA 版本"
  [[ "${LINUX_INIT_USER_PASSWORD:-}" != *$'\n'* && "${LINUX_INIT_USER_PASSWORD:-}" != *$'\r'* ]] || die 13 "密码不得包含换行"
  if (( WITH_CUDA )) || [[ -n "$ARG_NVIDIA_DRIVER" ]]; then WITH_NVIDIA=1; fi
  if [[ -n "$PROFILE" ]]; then
    if [[ -n "$FORCE_STEP" ]] || (( ARG_ALL || ${#RUN_MODULES[@]} || WITH_NVIDIA )); then
      die 13 "场景不能与模块编号、--all、--force-step 或 GPU 安装混用"
    fi
    case "$PROFILE" in
      panel|web) ;;
      panel-only) (( ! WITH_DOCKER )) || die 13 "需要 Docker 请使用 --profile panel" ;;
      core) (( ! WITH_DOCKER && ! WITH_PANEL )) || die 13 "需要 Docker 或面板请选择对应场景" ;;
      docker) (( ! WITH_PANEL )) || die 13 "请选择含 1Panel 的场景" ;;
      *) die 13 "未知场景，请选择 panel / panel-only / core / docker / web" ;;
    esac
  fi
  if [[ -n "$PANEL_PORT" ]]; then
    if ! valid_port "$PANEL_PORT" || [[ "$PANEL_PORT" == "${ARG_SSH_PORT:-22222}" ]]; then
      die 13 "面板端口须在 1024–65535 之间，并与 SSH 不同"
    fi
  fi
  panel_user_ok "$PANEL_USER" || die 13 "面板账号限 3–30 位英文字母、数字和下划线"
  [[ -z "$PANEL_ALLOW_IP" ]] || valid_ipv4 "$PANEL_ALLOW_IP" || die 13 "请指定单个 IPv4 地址"
  [[ -z "$PANEL_PACKAGE" || ( -f "$PANEL_PACKAGE" && -r "$PANEL_PACKAGE" ) ]] || die 13 "面板安装包不可读"
  [[ -z "${LINUX_INIT_PANEL_PASSWORD:-}" ]] || panel_password_ok "$LINUX_INIT_PANEL_PASSWORD" ||
    die 13 "面板密码须为 12–30 位，含大小写字母和数字，可用符号 _!@%,."
  # 值校验
  case "$ARG_TUNE" in mild|aggressive|off) ;; *) die 13 "--tune 仅支持 mild|aggressive|off" ;; esac
  if [[ -n "$ARG_TOOLS" ]]; then case "$ARG_TOOLS" in basic|dev|none) ;; *) die 13 "--tools 仅支持 basic|dev|none" ;; esac; fi
  if [[ "$SKIP_USER" -eq 1 && $SKIP_SSH -eq 0 ]]; then
    warn "--skip-user 时模块 11（SSH 加固）必须一并跳过（无用户可登录）→ 已自动跳过"
    SKIP_SSH=1
  fi
}
parse_positional() {
  [[ "$1" =~ ^([1-9]|1[0-4])$ ]] || die 13 "无效模块 ID: $1（1-14，--help 查看用法）"
  RUN_MODULES+=("$1")
}

install_keygen() {
  local pkg=openssh-clients
  [[ "$OS_FAMILY" == debian ]] && pkg=openssh-client
  run_cmd "$PKG" install -y "$pkg"
}
will_run() {
  [[ " ${RUN_MODULES[*]} " == *" $1 "* ]] && ! module_should_skip "$1" && ! already_done "$1"
}
validate_plan() {
  local id
  if will_run 10; then docker_preflight || die 13 "Docker 预检未通过，尚未执行任何模块"; fi
  if will_run 14; then panel_preflight || die 13 "1Panel 预检未通过，尚未执行任何模块"; fi
  if [[ -z "$TARGET_USER" ]] && already_done 9; then TARGET_USER="$(state_get INFO_USER)"; fi
  if { will_run 9 || { will_run 10 && [[ -z "$PROFILE" && "$WITH_PANEL" == 0 ]]; } || will_run 11; } && [[ -n "$TARGET_USER" ]] && id -u "$TARGET_USER" >/dev/null 2>&1 && ! normal_account "$TARGET_USER"; then
    die 13 "拒绝修改系统账户或不可登录账户"
  fi
  if will_run 5; then
    for id in ${NIC_PLAN[@]+"${NIC_PLAN[@]}"}; do
      ip link show dev "${id%%|*}" >/dev/null || die 13 "指定网卡不存在或缺少 iproute 工具"
    done
  fi
  if (( ASSUME_YES )) && { will_run 9 || will_run 11; }; then
    [[ -n "$TARGET_USER" ]] || die 13 "无人值守用户或 SSH 配置必须指定 --user"
    if will_run 9; then
      if (( ! ${#ARG_PUBKEYS[@]} )) && [[ -z "$ARG_PUBKEY_FILE$ARG_PUBKEY_URL" ]] &&
         ! id -u "$TARGET_USER" >/dev/null 2>&1; then
        if will_run 11; then die 13 "新用户启用 SSH 加固前必须提供公钥"; fi
        [[ -n "${LINUX_INIT_USER_PASSWORD:-}" ]] || die 13 "新用户必须提供密码或公钥"
      fi
      if (( SUDO_REQUIRE_PASSWORD )) && [[ -z "${LINUX_INIT_USER_PASSWORD:-}" ]] &&
        ! passwd -S "$TARGET_USER" 2>/dev/null | grep -Eq '^[^ ]+ (P|PS) '; then
        die 13 "--sudo-require-password 需要账户密码"
      fi
      if ! command -v ssh-keygen >/dev/null; then
        install_keygen || die 12 "无法安装 ssh-keygen"
      fi
      collect_pubkeys || die 13 "公钥预检失败"
      if (( ! ${#PUBKEYS[@]} )) && [[ -z "${LINUX_INIT_USER_PASSWORD:-}" ]] && ! account_has_keys "$TARGET_USER"; then
        die 13 "请为新用户提供公钥或密码"
      fi
    fi
    if will_run 11 && (( ! ${#PUBKEYS[@]} )) && ! account_has_keys "$TARGET_USER"; then
      die 13 "SSH 加固需要有效公钥，请先运行模块 9 或指定 --skip-ssh"
    fi
  fi
}

# ================================================================ 主入口
main() {
  parse_args "$@"
  [[ $SHOW_VERSION -eq 1 ]] && { printf 'linux-init.sh %s（需求文档 %s）\n' "$SCRIPT_VERSION" "$REQ_DOC_VERSION"; exit 0; }
  [[ $SHOW_HELP -eq 1 ]] && { usage; exit 0; }

  local id
  if (( CHECK_ONLY )); then DRY_RUN=1; detect_os; show_check; return 0; fi
  detect_os
  if (( DRY_RUN )); then
    info "只读预演，按无人值守默认选项展示。不会验证网络、软件仓库或远程登录"
    ASSUME_YES=1
  else
    init_runtime
    if is_text_console; then
      warn "Text console detected: CJK may be unreadable. Please run via SSH from your desktop."
    fi
  fi
  info "系统: ${PRETTY_NAME:-$OS_ID}  LinuxInit v$SCRIPT_VERSION"

  plan_run
  if (( DRY_RUN )); then
    if command -v ssh-keygen >/dev/null; then
      for id in ${ARG_PUBKEYS[@]+"${ARG_PUBKEYS[@]}"}; do valid_pubkey "$id" || die 13 "公钥格式无效"; done
      if [[ -n "$ARG_PUBKEY_FILE" ]]; then read_pubkeys < "$ARG_PUBKEY_FILE" || die 13 "公钥文件校验失败"; fi
    fi
    for id in "${RUN_MODULES[@]}"; do preview_module "$id"; done
    return 0
  fi
  validate_plan
  local current=0
  for id in "${RUN_MODULES[@]}"; do
    [[ "$id" == 13 ]] && continue
    current=$((current+1))
    printf '\n%s[%s/%s]%s %s\n' "$C_BOLD" "$current" "$((${#RUN_MODULES[@]}-1))" "$C_OFF" "${MODULE_NAME[$id]}"
    if ! run_module "$id" && [[ "$id" == 1 && "$STRICT_MIRROR" == 1 ]]; then
      err "严格换源失败，停止后续操作"; break
    fi
  done
  run_module 13
  if (( ${#FAILED_MODULES[@]} )); then
    err "存在失败模块: ${FAILED_MODULES[*]}（详见日志 $LOG_FILE）"
    exit 20
  fi
  exit 0
}

# 仅直接执行时运行（支持 source 做单元测试）
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
