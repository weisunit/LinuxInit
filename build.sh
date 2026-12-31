#!/usr/bin/env bash
# 在 macOS 和 Linux 生成相同的单文件，并同步引导中的 SHA256。
set -euo pipefail
cd "$(dirname "$0")"
out=dist/linux-init.sh
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT

hash() {
  if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | awk '{print $1}'
}
compare_files() {
  if command -v cmp >/dev/null; then
    cmp "$1" "$2"
  else
    [[ -f "$1" && -f "$2" && "$(hash "$1")" == "$(hash "$2")" ]]
  fi
}
encode() {
  local file="vendor/$1.sh" digest
  digest="$(hash "$file")"
  grep -F "$1.sh" vendor/README.md | grep -Fq "$digest" || {
    echo "vendor 摘要和版本表不一致: $file" >&2; exit 1
  }
  bash -n "$file"
  base64 < "$file" | tr -d '\n' > "$tmp/$1"
}
verify() {
  local name="$1" key="$2"
  sed -n "s/^${key}=\"\\([^\"]*\\)\"$/\\1/p" "$tmp/main" > "$tmp/b64"
  base64 -d < "$tmp/b64" > "$tmp/raw" 2>/dev/null || base64 -D < "$tmp/b64" > "$tmp/raw"
  compare_files "vendor/$name.sh" "$tmp/raw"
}
encode ChangeMirrors
encode DockerInstallation
# 将长 Base64 行放在文件中传递，避免 Linux 的单个 argv 长度限制。
awk -v dir="$tmp" '
  function embed(key,name,  data,file) {
    file=dir "/" name
    if ((getline data < file) != 1) exit 1
    close(file)
    print key "=\"" data "\""
  }
  function library(file,  line,rc) {
    while ((rc=getline line < file)>0) print line
    close(file)
    if (rc<0) exit 1
  }
  /^# shellcheck source=lib\// {next}
  /^source .*\/lib\/panel\.sh"/ {library("lib/panel.sh"); next}
  /^source .*\/lib\/guide\.sh"/ {library("lib/guide.sh"); next}
  /^VENDOR_MAIN_B64=/   {embed("VENDOR_MAIN_B64","ChangeMirrors"); next}
  /^VENDOR_DOCKER_B64=/ {embed("VENDOR_DOCKER_B64","DockerInstallation"); next}
  {print}
' linux-init.sh > "$tmp/main"
bash -n "$tmp/main"
grep -q '^step_14()' "$tmp/main"
grep -q '^choose_profile()' "$tmp/main"
verify ChangeMirrors VENDOR_MAIN_B64
verify DockerInstallation VENDOR_DOCKER_B64
digest="$(hash "$tmp/main")"
sed "s/^DIST_SHA256=.*/DIST_SHA256=\"$digest\"/" init.sh > "$tmp/init"
grep -qx "DIST_SHA256=\"$digest\"" "$tmp/init"
bash -n "$tmp/init"
case "${1:-}" in
  --check) compare_files "$tmp/main" "$out"; compare_files "$tmp/init" init.sh ;;
  "") mkdir -p dist; install -m 755 "$tmp/main" "$out"; install -m 644 "$tmp/init" init.sh ;;
  *) echo "用法: ./build.sh [--check]" >&2; exit 1 ;;
esac
echo "两个 vendor 均已校验，$out SHA256 $digest"
