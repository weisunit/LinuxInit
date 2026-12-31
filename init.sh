#!/usr/bin/env bash
# LinuxInit 下载引导。请从可信渠道取得本文件，校验值由 build.sh 同步。
# LINUX_INIT_VERSION 指定分支或标签，跨版本时同时提供可信的 LINUX_INIT_SHA256。
# LINUX_INIT_DEST 可修改默认保存路径 ~/linux-init.sh。
set +x
set -u
umask 077
REPO=weisunit/LinuxInit
DIST_SHA256="4c4c2145484998df24b3bc8dbe004a8669c005bfbfff78211e18d26d2b86a1c9"
TAG="${LINUX_INIT_VERSION:-main}"
DEST="${LINUX_INIT_DEST:-$HOME/linux-init.sh}"
EXPECTED="${LINUX_INIT_SHA256:-$DIST_SHA256}"
export -n LINUX_INIT_USER_PASSWORD LINUX_INIT_PANEL_PASSWORD

abort() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }
[[ "$TAG" =~ ^[a-zA-Z0-9_][-a-zA-Z0-9_./]*$ && "$TAG" != *..* ]] || abort "无效版本"
[[ "$EXPECTED" =~ ^[a-fA-F0-9]{64}$ ]] || abort "无效 SHA256"
[[ "$DEST" == /* && ! -L "$DEST" && ( ! -e "$DEST" || -f "$DEST" ) ]] || abort "目标必须是绝对路径，不能是链接或目录"
command -v sha256sum >/dev/null || abort "缺少 sha256sum，请安装 coreutils"
tmp="$(mktemp -d "${DEST%/*}/.linux-init-boot.XXXXXX")" || abort "无法在目标目录暂存下载"
cleanup() { rm -rf -- "$tmp"; }
trap cleanup EXIT
candidate="$tmp/linux-init.sh"

fetch() {
  if command -v curl >/dev/null; then
    curl -q -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 8 --max-time 45 -o "$2" "$1"
  elif command -v wget >/dev/null; then
    wget --https-only --tries=1 --timeout=40 -qO "$2" "$1"
  else
    abort "请先安装 curl 或 wget 和 ca-certificates"
  fi
}
verify() {
  local sum
  sum="$(sha256sum "$candidate")" || return 1
  [[ "${sum%% *}" == "${EXPECTED,,}" ]] && bash -n "$candidate"
}
download() {
  local url
  if command -v tar >/dev/null && fetch "https://codeload.github.com/$REPO/tar.gz/$TAG" "$tmp/repo.tar.gz" &&
    tar -xzOf "$tmp/repo.tar.gz" --wildcards '*/dist/linux-init.sh' > "$candidate" && verify; then
    return 0
  fi
  for url in \
    "https://raw.githubusercontent.com/$REPO/$TAG/dist/linux-init.sh" \
    "https://fastly.jsdelivr.net/gh/$REPO@$TAG/dist/linux-init.sh" \
    "https://cdn.jsdelivr.net/gh/$REPO@$TAG/dist/linux-init.sh" \
    "https://ghproxy.net/https://raw.githubusercontent.com/$REPO/$TAG/dist/linux-init.sh"; do
    if fetch "$url" "$candidate" && verify; then return 0; fi
    printf '[WARN] 下载或校验失败，切换通道\n' >&2
  done
  return 1
}

download || abort "下载或校验失败，原文件已保留。请核对引导脚本、版本和可信 SHA256"
# 下载引导本身需联网，但只读参数不落盘到最终路径，也不提权。
for arg in "$@"; do
  case "$arg" in
    --check|--dry-run|--help|-h|--version|-V) bash "$candidate" "$@"; exit $? ;;
  esac
done
if ! chmod 700 "$candidate" || ! mv -fT -- "$candidate" "$DEST"; then abort "保存脚本失败"; fi
printf '[ OK ] SHA256 校验通过，已保存到 %s\n' "$DEST" >&2
cleanup
trap - EXIT
if [[ -n "${LINUX_INIT_USER_PASSWORD:-}" ]]; then export LINUX_INIT_USER_PASSWORD; fi
if [[ -n "${LINUX_INIT_PANEL_PASSWORD:-}" ]]; then export LINUX_INIT_PANEL_PASSWORD; fi
if (( EUID == 0 )); then exec bash "$DEST" "$@"; fi
command -v sudo >/dev/null || abort "请切换到 root 后执行 bash $DEST"
if [[ -n "${LINUX_INIT_USER_PASSWORD:-}${LINUX_INIT_PANEL_PASSWORD:-}" ]]; then
  exec sudo --preserve-env=LINUX_INIT_USER_PASSWORD,LINUX_INIT_PANEL_PASSWORD bash "$DEST" "$@"
fi
exec sudo bash "$DEST" "$@"
