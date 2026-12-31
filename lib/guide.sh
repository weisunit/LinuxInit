#!/usr/bin/env bash
# 新手路径只选取必要模块。菜单、CLI 和预演共享场景定义。
PROFILE="" CHECK_ONLY=0
show_check() {
  local PANEL_PORT="$PANEL_PORT" free mem docker_status="未检测到" panel_status="未检测到" fw
  free="$(df -Pk / 2>/dev/null | awk 'NR==2{printf "%.1f GiB", $4/1048576}')"
  mem="$(awk '/MemTotal/{printf "%.1f GiB", $2/1048576}' /proc/meminfo 2>/dev/null || true)"
  if command -v docker >/dev/null; then docker_status="已找到命令"; fi
  if panel_present; then panel_status="已有安装痕迹，保留现状"; fi
  printf '\n  %s · %s\n  可用磁盘 %s   内存 %s\n  Docker %s   1Panel %s\n' \
    "${PRETTY_NAME:-$OS_ID}" "$(uname -m)" "${free:-未知}" "${mem:-未知}" "$docker_status" "$panel_status"
  if [[ ! -d /run/systemd/system || -e /.dockerenv || -e /run/.containerenv ]]; then
    warn "实际安装需要使用 systemd 的 Linux 主机。这里可以预演"
    return 0
  fi
  if (( EUID != 0 )); then info "实际安装需 sudo 或 root。普通用户检查可能不完整"; fi
  if panel_present; then
    if panel_services; then ok "1Panel 两项服务均在运行"; else warn "1Panel 服务不完整，请先检查现有安装"; fi
    panel_recovery
  elif panel_arch "$(uname -m)"; then
    info "匹配的安装包  1Panel $PANEL_VERSION / $PANEL_ARCH"
    if panel_choose_port && panel_free_port "$PANEL_PORT"; then
      ok "可用面板端口 $PANEL_PORT（实际安装前会再次检查）"
    else
      warn "请在安装时重新选择面板端口"
    fi
  fi
  if command -v docker >/dev/null; then
    if systemctl is-active --quiet docker; then ok "Docker 服务运行中"; else warn "请检查本机 Docker 服务"; fi
  fi
  docker_preflight || warn "仍可选择只安装面板"
  fw="$(panel_firewall || true)"
  info "防火墙  ${fw:-未确认 UFW 或 firewalld 在运行}。请另行核对云安全组"
}
show_menu() {
  printf '\n%sLinuxInit v%s   新装机助手%s\n' "$C_BOLD" "$SCRIPT_VERSION" "$C_OFF"
  hr
  printf '  回车  跟随向导选择用途（首次使用推荐）\n'
  printf '    p   快速部署 1Panel 和 Docker\n'
  printf '    c   检查这台机器能否安装      v   上次报告\n'
  printf '    m   按模块自选                q   退出\n'
  printf '  也可直接输入模块编号，如 2 3 8。高级全量模式用 a\n'
  printf '  Enter = wizard | p = 1Panel | m = modules | q = quit\n'
}
show_modules() {
  local id
  hr
  for id in "${MODULE_ORDER[@]}"; do
    printf '  %2s  %s  ' "$id" "${MODULE_NAME[$id]}"
    menu_status_line "$id"
    printf '\n'
  done
  printf '  输入编号，用空格分开。13 报告始终最后执行。回车返回\n'
}
choose_profile() {
  local choice
  while true; do
    hr
    printf '  你想用这台机器做什么？\n\n'
    printf '  1  用浏览器管理服务器、安装网站和应用（1Panel + Docker）\n'
    printf '  2  只安装 1Panel，暂不安装 Docker，应用商店功能受限\n'
    printf '  3  基础环境，校准时间并安装常用工具\n'
    printf '  4  只准备 Docker 容器环境\n'
    printf '  5  新建网站服务器，基础环境 + Docker + 1Panel\n'
    printf '  这些方案都不会更改 SSH、网卡、系统账号或关闭防火墙。\n'
    read -rp '  选 1–5 [默认 1]，b 返回，q 退出 > ' choice </dev/tty || exit 0
    case "${choice,,}" in
      1|"") PROFILE=panel ;;
      2) PROFILE=panel-only ;;
      3) PROFILE=core ;;
      4) PROFILE=docker ;;
      5) PROFILE=web ;;
      b) return 1 ;;
      q) exit 0 ;;
      *) warn "请输入 1 到 5 的数字，或输入 b 返回"; continue ;;
    esac
    return 0
  done
}
select_profile() {
  WITH_DOCKER=0
  case "$PROFILE" in
    panel) RUN_MODULES=(10 14) ;;
    panel-only) RUN_MODULES=(14) ;;
    core) RUN_MODULES=(3 8) ;;
    docker) RUN_MODULES=(10) ;;
    web) RUN_MODULES=(3 8 10 14) ;;
    *) die 13 "未知场景，请选择 panel / panel-only / core / docker / web" ;;
  esac
  if [[ "$PROFILE" == panel ]] && panel_present; then RUN_MODULES=(14); fi
}
docker_plan() {
  if [[ ! -r /etc/os-release && "$DRY_RUN" == 1 ]]; then
    printf '若已有 Docker 则检查并复用，否则安装 Docker CE 和 Compose'
  elif command -v docker >/dev/null; then
    printf '复用本机 Docker，检查服务和 Compose，保留现有配置'
  else
    printf '安装 Docker CE 和 Compose，镜像加速器 %s' "${ARG_DOCKER_REGISTRY:-docker.1ms.run}"
  fi
}
panel_plan() {
  if panel_present; then
    printf '检测到安装痕迹，仅检查服务，不覆盖现有面板'
  else
    printf '安装 1Panel %s 到 /opt/1panel，TCP %s，账号 %s' "$PANEL_VERSION" "${PANEL_PORT:-自动从 10086 起选择}" "$PANEL_USER"
    if [[ -n "$PANEL_ALLOW_IP" ]]; then printf '，追加放行 %s' "$PANEL_ALLOW_IP"; else printf '，保留防火墙规则'; fi
  fi
}
edit_panel() {
  local value
  while true; do
    read -rp "  面板端口 [回车保留 $PANEL_PORT] > " value </dev/tty || exit 0
    [[ -n "$value" ]] || break
    if panel_free_port "$value"; then PANEL_PORT="$value"; break; fi
    warn "请输入 1024–65535 之间未占用且与 SSH 不同的端口"
  done
  while true; do
    read -rp "  管理账号 [回车保留 $PANEL_USER] > " value </dev/tty || exit 0
    [[ -n "$value" ]] || break
    if panel_user_ok "$value"; then PANEL_USER="$value"; break; fi
    warn "账号限 3–30 位英文字母、数字和下划线"
  done
  if panel_firewall >/dev/null; then
    printf '  默认不开放端口。需要直连时可追加允许一台电脑，不会收紧已有规则。\n'
    while true; do
      read -rp "  允许的 IPv4 [回车保留 ${PANEL_ALLOW_IP:-不添加}，- 清除] > " value </dev/tty || exit 0
      case "$value" in
        "") break ;;
        -) PANEL_ALLOW_IP=""; break ;;
        *) if valid_ipv4 "$value"; then PANEL_ALLOW_IP="$value"; break; fi ;;
      esac
      warn "请填写单个 IPv4 地址"
    done
  fi
}
review_plan() {
  local id choice can_edit=0 from_menu="$1"
  if (( WITH_PANEL )) && ! panel_present; then
    if ! panel_choose_port; then exit 13; fi
    can_edit=1
  fi
  while true; do
    hr
    printf '  核对安装计划 · 输入 y 才会开始\n'
    for id in "${RUN_MODULES[@]}"; do
      [[ "$id" != 13 ]] || continue
      if module_should_skip "$id"; then printf '  · 跳过 %s\n' "${MODULE_NAME[$id]}"; continue; fi
      if already_done "$id"; then printf '  · 已完成，跳过 %s\n' "${MODULE_NAME[$id]}"; continue; fi
      case "$id" in
        3) printf '  · 时区 %s，启用网络校时\n' "${ARG_TIMEZONE:-Asia/Shanghai}" ;;
        8) printf '  · 安装常用工具（%s）\n' "${ARG_TOOLS:-basic}" ;;
        6) danger "将询问是否关闭防火墙和 SELinux，请核对云安全组" ;;
        10) if [[ -n "$PROFILE" || "$WITH_PANEL" == 1 ]]; then printf '  · %s\n' "$(docker_plan)"
            else printf '  · Docker 安装或更换镜像加速器\n'; fi ;;
        11) danger "将询问是否更改 SSH 登录方式。务必保留当前连接" ;;
        14) printf '  · %s\n' "$(panel_plan)" ;;
        *) printf '  · %s\n' "${MODULE_NAME[$id]}" ;;
      esac
    done
    if (( can_edit )); then
      if [[ -z "${LINUX_INIT_PANEL_PASSWORD:-}" ]]; then
        printf '  安装后屏幕会显示网址和随机密码，请立即保存。\n'
      fi
      danger "面板能管理整台服务器。请先用安全组限制 TCP $PANEL_PORT 的公网访问"
      printf '  不清楚怎么放行时保留默认设置，安装后按提示用 SSH 隧道访问。\n'
      printf '  e 修改端口、账号和访问选项\n'
    fi
    if [[ "$from_menu" == 1 ]]; then printf '  b 返回菜单\n'; fi
    read -rp '  y 开始，回车或 q 取消 > ' choice </dev/tty || exit 0
    case "${choice,,}" in
      y|yes)
        if (( can_edit )) && ! panel_free_port "$PANEL_PORT"; then
          warn "端口 $PANEL_PORT 已被占用，请按 e 选择其他端口"; continue
        fi
        PANEL_CONFIRMED=1; return 0 ;;
      e) if (( can_edit )); then edit_panel; else warn "当前计划没有可编辑的面板设置"; fi ;;
      b) return 1 ;;
      ""|q|n|no) info "已取消，未执行安装"; exit 0 ;;
      *) warn "输入 y 开始，或按回车取消" ;;
    esac
  done
}

menu_loop() {
  local inp token
  local -a tokens
  while true; do
    show_menu
    read -rp '  选择 [回车进入向导] > ' inp </dev/tty || die 13 "没有可用终端，请交互登录或显式指定参数"
    case "${inp,,}" in
      m)
        show_modules
        read -rp '  模块编号 > ' inp </dev/tty || exit 0
        [[ -n "$inp" ]] || continue ;;
    esac
    case "${inp,,}" in
      q|quit|exit) info "再见"; exit 0 ;;
      b) continue ;;
      v|view) if [[ -f "$REPORT_FILE" ]]; then cat "$REPORT_FILE"; else info "尚无历史报告"; fi; continue ;;
      c) show_check; continue ;;
      a|all)
        danger "全量模式可能更换软件源、升级系统、调整网络、账号和 SSH。仅部署面板请选 p"
        confirm "继续进入高级全量配置？" n || continue
        ARG_ALL=1; return 0 ;;
      p) PROFILE=panel; return 0 ;;
      ""|w) choose_profile || continue; return 0 ;;
      *)
        read -ra tokens <<< "$inp"
        for token in "${tokens[@]}"; do
          if [[ ! "$token" =~ ^([1-9]|1[0-4])$ ]]; then
            warn "无效编号 $token，未执行任何模块。请输入 1–14 或 m 查看列表"; continue 2
          fi
        done
        RUN_MODULES=("${tokens[@]}")
        return 0 ;;
    esac
  done
}

prepare_selection() {
  local id selected
  if [[ -n "$PROFILE" ]]; then
    select_profile
    ARG_TOOLS_SET=1
  fi
  if [[ -n "$FORCE_STEP" ]]; then RUN_MODULES+=("$FORCE_STEP"); fi
  for id in ${RUN_MODULES[@]+"${RUN_MODULES[@]}"}; do
    case "$id" in 10) WITH_DOCKER=1 ;; 12) WITH_NVIDIA=1 ;; 14) WITH_PANEL=1 ;; esac
  done
  if (( WITH_PANEL )); then
    KEEP_FIREWALL=1
    RUN_MODULES+=(14)
    if (( WITH_DOCKER )); then RUN_MODULES+=(10); fi
  fi
  if (( ARG_ALL || ! ${#RUN_MODULES[@]} )); then
    if (( ! ASSUME_YES )); then
      if (( ! WITH_DOCKER )) && confirm "安装 Docker？" n; then WITH_DOCKER=1; fi
      if (( ! WITH_NVIDIA )) && confirm "检测并安装 NVIDIA 驱动？" n; then WITH_NVIDIA=1; fi
    fi
    RUN_MODULES=("${MODULE_ORDER[@]}")
  fi
  selected=" ${RUN_MODULES[*]} 13 "
  RUN_MODULES=()
  for id in "${MODULE_ORDER[@]}"; do
    if [[ "$id" == 14 && "$WITH_PANEL" == 0 ]]; then continue; fi
    if [[ "$selected" == *" $id "* ]]; then RUN_MODULES+=("$id"); fi
  done
}

plan_run() {
  local from_menu=0
  local original_firewall="$KEEP_FIREWALL" original_tools="$ARG_TOOLS_SET"
  local original_docker="$WITH_DOCKER" original_nvidia="$WITH_NVIDIA"
  while true; do
    if (( ! ${#RUN_MODULES[@]} && ! ASSUME_YES && ! ARG_ALL && ! WITH_PANEL )) &&
       [[ -z "$PROFILE$FORCE_STEP" ]]; then
      if [[ "$(state_get STEP_12_STATUS)" == pending && "$(state_get NVIDIA_BOOT_ID)" != "$BOOT_ID" ]]; then
        info "检测到待验证的 NVIDIA 驱动，继续模块 12"
        RUN_MODULES=(12)
      else
        from_menu=1
        menu_loop
      fi
    fi
    prepare_selection
    if (( ASSUME_YES )) || [[ -z "$PROFILE" && "$WITH_PANEL" == 0 && "$from_menu" == 0 ]]; then return 0; fi
    if ! ( : </dev/tty ) 2>/dev/null; then die 13 "当前没有交互终端。请先预演，自动部署时加 --yes 并按需提供面板密码"; fi
    if review_plan "$from_menu"; then return 0; fi
    if (( ! from_menu )); then info "已取消，未执行安装"; exit 0; fi
    RUN_MODULES=() PROFILE="" ARG_ALL=0 WITH_PANEL=0 WITH_DOCKER="$original_docker" WITH_NVIDIA="$original_nvidia"
    KEEP_FIREWALL="$original_firewall" ARG_TOOLS_SET="$original_tools"
    PANEL_PORT="" PANEL_USER=paneladmin PANEL_ALLOW_IP=""
  done
}
