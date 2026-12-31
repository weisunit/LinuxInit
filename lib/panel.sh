#!/usr/bin/env bash
# LinuxInit 模块 14。固定官方中文稳定包，升级时重新核对所有架构以及安装器接口。
PANEL_VERSION=v2.6.2
PANEL_BASE=https://resource.fit2cloud.com/1panel/package/v2/stable
PANEL_INSTALLER_SHA=3faa744fd158283470b48b3a971dc98cc390c7f291d4287b170416ae862dd28f
PANEL_PORT="" PANEL_USER=paneladmin PANEL_PACKAGE="" PANEL_ALLOW_IP=""
PANEL_ARCH="" PANEL_DIGEST="" PANEL_DIR=""
WITH_PANEL=0 PANEL_FRESH=0 PANEL_CONFIRMED=0
PANEL_LOGIN_ENTRY="" PANEL_LOGIN_PASSWORD=""
export -n PANEL_LOGIN_PASSWORD PANEL_LOGIN_ENTRY
panel_user_ok() { [[ "$1" =~ ^[A-Za-z0-9_]{3,30}$ ]]; }

panel_arch() {
  case "$1" in
    x86_64|amd64) PANEL_ARCH=amd64; PANEL_DIGEST=6023a068cc9fff784e0e26347cb44209f151f371fec9cd9483b8f069088de125 ;;
    arm64|aarch64) PANEL_ARCH=arm64; PANEL_DIGEST=208a347eafeb981ad9eb5cfeb43d7e0523222ec14ac37c4658fb19de642eb31a ;;
    armv7l) PANEL_ARCH=armv7; PANEL_DIGEST=03bf98aa06c99135056c4bf3e4f0cfa5de3f69112a3b2d863eae19594baaa432 ;;
    ppc64le) PANEL_ARCH=ppc64le; PANEL_DIGEST=05f7b53faa655700fa956b5465af1b93be06487cc8a04378edf385e386568536 ;;
    riscv64) PANEL_ARCH=riscv64; PANEL_DIGEST=7ed3095961592cb9f8fec93c7d7c710c052416950b92542a5fc26221f6fbb095 ;;
    s390x) PANEL_ARCH=s390x; PANEL_DIGEST=578d16fd3e842d94d3f9b7d02cc251f76735c9378f9a9a17e6bb6c2f972c174b ;;
    *) err "该 CPU 架构没有已校验的 1Panel 安装包"; return 1 ;;
  esac
}
panel_present() {
  local f
  for f in /opt/1panel /etc/1panel /usr/{local/,}bin/{1pctl,1panel,1panel-core,1panel-agent} \
           /{etc,usr/lib}/systemd/system/1panel{,-core,-agent}.service; do
    [[ -e "$f" || -L "$f" ]] && return 0
  done
  command -v 1pctl >/dev/null || command -v 1panel >/dev/null
}
panel_services() {
  systemctl is-active --quiet 1panel-core.service && systemctl is-active --quiet 1panel-agent.service
}
panel_password_ok() {
  # 原始凭据经过上游 1pctl 的 shell 赋值，限制字符以兼容首次启动和重置。
  [[ "$1" =~ ^[a-zA-Z0-9_!@%,.]{12,30}$ && "$1" =~ [A-Z] && "$1" =~ [a-z] && "$1" =~ [0-9] ]]
}
panel_has_tty() { ( : >/dev/tty ) 2>/dev/null; }
panel_free_port() {
  local port="$1" listeners
  valid_port "$port" && [[ "$port" != "${ARG_SSH_PORT:-22222}" ]] || return 1
  if command -v ss >/dev/null 2>&1; then
    listeners="$(ss -H -lntu "sport = :$port" 2>/dev/null)" || return 1
    [[ -z "$listeners" ]]
  elif [[ -r /proc/net/tcp ]]; then
    local hex file
    local -a tables=()
    for file in /proc/net/{tcp,tcp6,udp,udp6}; do
      if [[ -r "$file" ]]; then tables+=("$file"); fi
    done
    printf -v hex '%04X' "$port"
    awk -v p="$hex" '$2 ~ (":" p "$") && ($4=="0A" || $4=="07") {exit 1}' "${tables[@]}" 2>/dev/null
  else
    # 跨平台只读预演不代表服务器上的端口可用。
    (( DRY_RUN ))
  fi
}
panel_choose_port() {
  local port
  [[ -z "$PANEL_PORT" ]] || return 0
  for ((port=10086; port<10186; port++)); do
    if panel_free_port "$port"; then PANEL_PORT="$port"; return 0; fi
  done
  err "没有找到可用端口，请通过 --panel-port 指定空闲端口"
  return 1
}
panel_space() {
  local path="$1" minimum="$2" free
  free="$(df -Pk "$path" | awk 'NR==2{print int($4/1024)}')"
  [[ "$free" =~ ^[0-9]+$ && "$free" -ge "$minimum" ]] || {
    err "$path 空间不足或不可读，建议至少留出 $minimum MiB"; return 1
  }
}
panel_paths_safe() {
  # 安装器会复制整个语言目录，遇到其他程序的同名文件时不能合并或跟随链接。
  if [[ -e /usr/local/bin/lang || -L /usr/local/bin/lang ]]; then
    err "检测到 /usr/local/bin/lang，请先查明来源并备份，已停止以避免覆盖"
    return 1
  fi
}
panel_preflight() {
  panel_present && return 0
  panel_arch "$(uname -m)" && panel_choose_port || return 1
  panel_paths_safe || return 1
  if [[ -n "$PANEL_PACKAGE" ]] && ! panel_verify_file "$PANEL_PACKAGE" "$PANEL_DIGEST"; then
    err "本地包校验失败，请检查架构和版本（$PANEL_ARCH / $PANEL_VERSION）"; return 1
  fi
  panel_free_port "$PANEL_PORT" || { err "面板端口 $PANEL_PORT 已用或与 SSH 冲突，请换一个端口"; return 1; }
  if [[ -z "${LINUX_INIT_PANEL_PASSWORD:-}" ]] && ! panel_has_tty; then
    err "当前没有终端可显示一次性密码。请用 LINUX_INIT_PANEL_PASSWORD 提供独立的面板密码"
    return 1
  fi
  if [[ -n "$PANEL_ALLOW_IP" ]] && ! panel_firewall >/dev/null; then
    err "未检测到运行中的 firewalld 或 UFW，不会替你开启防火墙。请去掉 --panel-allow-ip 并手工配置访问控制"
    return 1
  fi
  panel_space "$VENDOR_TMP" 512 || return 1
  panel_space /usr/local 512 || return 1
  panel_space / 1024 || return 1
  if [[ -d /opt ]]; then panel_space /opt 1024 || return 1; fi
}
panel_firewall() {
  if command -v firewall-cmd >/dev/null && systemctl is-active --quiet firewalld; then
    echo firewalld
  elif command -v ufw >/dev/null && LC_ALL=C ufw status 2>/dev/null | grep -q '^Status: active'; then
    echo ufw
  else
    return 1
  fi
}
panel_allow_client() {
  local backend zone nic rule
  [[ -n "$PANEL_ALLOW_IP" ]] || return 0
  backend="$(panel_firewall)" || return 1
  if [[ "$backend" == ufw ]]; then
    run_cmd ufw allow proto tcp from "$PANEL_ALLOW_IP" to any port "$PANEL_PORT"
  else
    nic="$(session_nic || true)"
    zone=""
    if [[ -n "$nic" ]]; then zone="$(firewall-cmd --get-zone-of-interface="$nic" 2>/dev/null)" || zone=""; fi
    [[ -n "$zone" && "$zone" != "no zone" ]] || zone="$(firewall-cmd --get-default-zone)" || return 1
    rule="rule family=\"ipv4\" source address=\"$PANEL_ALLOW_IP/32\" port port=\"$PANEL_PORT\" protocol=\"tcp\" accept"
    run_cmd firewall-cmd --zone="$zone" --permanent --add-rich-rule="$rule" &&
      run_cmd firewall-cmd --zone="$zone" --add-rich-rule="$rule"
  fi
}

panel_require_tools() {
  local ip_pkg=iproute which_pkg=which
  local -a deps=()
  if [[ "$OS_FAMILY" == debian ]]; then ip_pkg=iproute2; which_pkg=debianutils; fi
  command -v ss >/dev/null || deps+=("$ip_pkg")
  command -v tar >/dev/null || deps+=(tar)
  command -v gzip >/dev/null || deps+=(gzip)
  command -v which >/dev/null || deps+=("$which_pkg")
  command -v curl >/dev/null || deps+=(curl)
  if [[ -z "$PANEL_PACKAGE" && ! -s /etc/ssl/certs/ca-certificates.crt && ! -s /etc/pki/tls/certs/ca-bundle.crt ]]; then
    deps+=(ca-certificates)
  fi
  if (( ${#deps[@]} )); then run_cmd "$PKG" install -y "${deps[@]}" || return 1; fi
  command -v sha256sum >/dev/null && command -v curl >/dev/null && command -v ss >/dev/null
}
panel_verify_file() {
  local sum
  sum="$(sha256sum < "$1")" || return 1
  [[ "${sum%% *}" == "$2" ]]
}

panel_extract() {
  local base="1panel-$PANEL_VERSION-linux-$PANEL_ARCH" archive="$VENDOR_TMP/1panel.tar.gz"
  PANEL_DIR="$VENDOR_TMP/$base"
  if [[ -n "$PANEL_PACKAGE" ]]; then
    cp -- "$PANEL_PACKAGE" "$archive" || return 1
  else
    info "正在从 1Panel 官方下载 $PANEL_VERSION（$PANEL_ARCH），请稍候…"
    curl -q -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 12 --retry 2 \
      --max-time 600 -o "$archive" "$PANEL_BASE/$PANEL_VERSION/release/$base.tar.gz" || {
        err "下载失败。可从官方取得 $base.tar.gz 后用 --panel-package 指定本地文件"; return 1
      }
  fi
  panel_verify_file "$archive" "$PANEL_DIGEST" || { err "1Panel 安装包 SHA256 不匹配，未解压或执行"; return 1; }
  tar --no-same-owner -xzf "$archive" -C "$VENDOR_TMP" || return 1
  panel_verify_file "$PANEL_DIR/install.sh" "$PANEL_INSTALLER_SHA" || {
    err "1Panel 安装脚本与已适配版本不一致，停止安装"; return 1
  }
  ok "官方安装包及安装器校验通过"
}

# 只对经过双重校验的 v2.6.2 临时副本进行适配。上游的 Docker、防火墙和结果打印
# 由 LinuxInit 负责。私密字段从标准输入传入，不能出现在命令行、tee 或上游的安装日志里。
panel_prepare_installer() {
  local src="$PANEL_DIR/install.sh" out="$PANEL_DIR/linuxinit-install.sh"
  printf 'cn\n' > "$PANEL_DIR/.selected_edition" || return 1
  awk '
    /^CONFIG_PASSWORD=/ {print "IFS= read -r CONFIG_PASSWORD || exit 1"; pw++; next}
    /^CONFIG_ENTRANCE=/ {print "IFS= read -r CONFIG_ENTRANCE || exit 1"; entry++; next}
    /^    (Install_Docker|Set_Firewall|Show_Result|Get_Ip)$/ {skip++; next}
    /^        rm -rf \$RUN_BASE_DIR\/\*/ {print "        :"; clean++; next}
    /log .*TXT_YOUR_PANEL_ENTRANCE/ {next}
    /^        systemctl start 1panel-agent / {
      print "        for ((t=0; t<30; t++)); do [[ -s /etc/1panel/.1panel ]] && break; sleep 1; done"
      print "        [[ -s /etc/1panel/.1panel ]] || exit 1"
      waitcore++
    }
    /^    cp \.\/1pctl / {print "    install -m 700 ./1pctl /usr/local/bin/1pctl || exit 1"; mode++; next}
    /^    sed -i -e "s#ORIGINAL_(PASSWORD|ENTRANCE)=/ {
      sub(/^    sed -i -e /,"    sed -i -f - /usr/local/bin/1pctl <<< ")
      sub(/ \/usr\/local\/bin\/1pctl$/, " || exit 1"); fields++
    }
    { print }
    END { if (pw!=1 || entry!=1 || skip!=4 || clean!=1 || fields!=2 || mode!=1 || waitcore!=1) exit 1 }
  ' "$src" > "$out" && bash -n "$out"
}
panel_random() {
  local value
  value="$(od -An -N "$1" -tx1 /dev/urandom | tr -d ' \n')" || return 1
  [[ "${#value}" -eq $((2 * $1)) ]] || return 1
  printf '%s' "$value"
}
panel_install() (
  umask 077
  cd "$PANEL_DIR" || exit 1
  # 以受控环境运行，避免透传系统账户密码、代理凭据或未申请的安装选项。
  printf '%s\n%s\n' "$1" "$2" | env -i PATH="$PATH" HOME=/root LANG=C TERM=dumb \
    /bin/bash ./linuxinit-install.sh --non-interactive --lang zh --install-dir /opt \
    --port "$PANEL_PORT" --username "$PANEL_USER" --install-docker n \
    --configure-accelerator n --replace-daemon-json n >/dev/null 2>&1
)

panel_healthy() {
  local i code
  for ((i=0; i<15; i++)); do
    if panel_services && ss -H -ltnp "sport = :$PANEL_PORT" | grep -q '"1panel-core"'; then
      code="$(curl -q -s --noproxy '*' --max-time 3 -o /dev/null -w '%{http_code}' \
        --config - <<< "url = \"http://127.0.0.1:$PANEL_PORT/$1\"")" || code=""
      [[ "$code" =~ ^(2[0-9][0-9]|30[1278])$ ]] && return 0
    fi
    sleep 1
  done
  return 1
}
panel_recovery() {
  info "查看入口与账号：sudo 1pctl user-info"
  info "重置密码：sudo 1pctl update password"
  info "查看服务：sudo systemctl status 1panel-core 1panel-agent"
}
panel_display() {
  local host ssh_port ssh_user connection="${SSH_CONNECTION:-}"
  host="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')"
  host="${host:-服务器IP}"
  ssh_port="$(state_get INFO_SSH_PORT)"
  ssh_port="${ssh_port:-${connection##* }}"
  ssh_user="$(state_get INFO_SSH_USER)"
  ssh_user="${ssh_user:-${SUDO_USER:-$(id -un)}}"
  if panel_has_tty; then
    {
      printf '\n=== 1Panel · 请立即保存登录信息，随机密码只显示一次 ===\n'
      printf '主机地址（仅限可信网络）  http://%s:%s/%s\n管理账号  %s\n' "$host" "$PANEL_PORT" "$1" "$PANEL_USER"
      if [[ -z "${LINUX_INIT_PANEL_PASSWORD:-}" ]]; then printf '初始密码  %s\n' "$2"; else printf '密码使用你提供的面板密码。\n'; fi
      printf '\n公网服务器建议从你的电脑建立 SSH 隧道，按实际登录信息替换主机地址和用户名。\n'
      printf 'ssh -N -L 127.0.0.1:%s:127.0.0.1:%s -p %s %s@服务器地址\n' "$PANEL_PORT" "$PANEL_PORT" "${ssh_port:-22}" "$ssh_user"
      printf '保持该窗口打开，在浏览器访问 http://127.0.0.1:%s/%s\n\n' "$PANEL_PORT" "$1"
    } >/dev/tty || warn "无法显示登录信息，请用下方命令查看入口并重置密码"
  fi
  info "首次登录后请启用 HTTPS 和两步验证。不要通过公网明文 HTTP 登录"
  if (( WITH_DOCKER )); then info "部署应用可在面板左侧打开「应用商店」，选择应用后点击安装"; fi
  panel_recovery
}
step_14() {
  local entry password
  export -n entry password
  if panel_present; then
    panel_recovery
    if panel_services; then ok "已安装 1Panel，核心和代理服务运行中，保留原有数据、配置和凭据"; return 0; fi
    err "检测到已有 1Panel 文件或旧版服务，未覆盖安装。请先检查上面的服务和数据目录"
    return 1
  fi
  if [[ "${RUN_STATUS[10]:-}" == failed ]]; then
    err "Docker 安装失败。解决后重试，或单独选择 14 仅安装面板"; return 1
  fi
  if (( ! PANEL_CONFIRMED )); then
    danger "1Panel 有管理整台服务器的权限。请先限制公网访问 TCP $PANEL_PORT"
    confirm "确认安装 1Panel 到 /opt/1panel？" n || { STEP_RESULT=skipped; return 0; }
  fi
  if ! panel_require_tools || ! panel_extract || ! panel_prepare_installer; then
    err "未能准备 1Panel 安装环境，请先检查依赖、安装包和剩余空间"
    return 1
  fi
  panel_paths_safe || return 1
  if panel_present || ! panel_free_port "$PANEL_PORT"; then err "文件或端口状态已变化，为防止覆盖而停止"; return 1; fi
  entry="$(panel_random 10)" || return 1
  password="${LINUX_INIT_PANEL_PASSWORD:-}"
  if [[ -z "$password" ]]; then password="$(panel_random 11)" || return 1; password="Li9!$password"; fi
  info "正在安装 1Panel 并等待两个服务启动，通常需要几十秒…"
  if ! panel_install "$entry" "$password" || ! panel_healthy "$entry"; then
    err "面板未通过安装或本机访问验证，未放行端口。请检查服务状态和 sudo journalctl -u 1panel-core -n 30"
    panel_recovery
    return 1
  fi
  state_set INFO_PANEL_VERSION "$PANEL_VERSION"
  state_set INFO_PANEL_PORT "$PANEL_PORT"
  PANEL_LOGIN_ENTRY="$entry" PANEL_LOGIN_PASSWORD="$password" PANEL_FRESH=1
  ok "1Panel 核心、代理、TCP $PANEL_PORT 监听和本机页面均已验证"
  if ! panel_allow_client; then
    err "面板已安装，但未能完整添加访问规则。请检查防火墙，勿重新安装"
    return 1
  fi
}
