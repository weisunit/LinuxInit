# LinuxInit 1.2.0

给新装的 Linux 服务器做初始化。第一次使用可按用途选择，也可以通过模块编号或命令行自动部署。实际安装需要 Bash 4+、root 和正在运行的 systemd。

## 一键启动 v1.2.0

在目标 Linux 服务器的 Bash 终端执行。需要 curl 和 sha256sum。引导会校验主脚本，保存到 `~/linux-init.sh`，普通用户通过 sudo 启动。

**部署 1Panel 和 Docker**

```bash
LINUX_INIT_VERSION=v1.2.0 bash <(curl -fsSL https://raw.githubusercontent.com/weisunit/LinuxInit/v1.2.0/init.sh) --profile panel
```

**进入交互菜单，自选安装内容**

```bash
LINUX_INIT_VERSION=v1.2.0 bash <(curl -fsSL https://raw.githubusercontent.com/weisunit/LinuxInit/v1.2.0/init.sh)
```

只想看计划时，可在第一条命令末尾加 `--dry-run`。无法访问 GitHub Raw 时，从 [v1.2.0 发布页](https://github.com/weisunit/LinuxInit/releases/tag/v1.2.0) 下载 `linux-init.sh` 和 `SHA256SUMS`，核对校验值后再运行。

## 第一次部署 1Panel

用上面第一条命令启动后，直接从第 1 步开始。若已将 [单文件脚本](dist/linux-init.sh) 上传到服务器，请先在脚本所在目录运行以下命令。已经是 root 时去掉 `sudo`。

```bash
sudo bash linux-init.sh --profile panel
```

1. 核对安装计划。默认从 TCP 10086 起选择空闲端口，管理账号为 `paneladmin`。可按 `e` 改端口和账号。
2. **先检查云安全组或上游防火墙。** 面板可以管理整台服务器，默认使用 HTTP，可能在所有网卡上监听。仅通过 SSH 隧道访问时，不需要在云安全组放行面板端口。请勿把面板端口开放给所有公网来源。
3. 输入 `y` 开始，回车取消。脚本先检查机器，安装或复用 Docker，再安装和验证 1Panel。请保存终端显示的完整入口、账号和随机密码。不要分享终端截图。
4. 在自己的电脑上新开终端，按提示运行 `ssh -N -L ...`，把主机地址、登录用户和 SSH 端口换成实际值。保持窗口打开，复制屏幕上的 `http://127.0.0.1:端口/随机入口` 到浏览器。首次登录建议启用 HTTPS 和两步验证。需要部署网站时，打开「应用商店」选择应用。

如果本地已有整个仓库，也可以在本地仓库根目录用一条命令上传并启动。请替换登录用户名和服务器地址，确保远端用户有 sudo 权限。

```bash
server=用户名@服务器地址 && scp dist/linux-init.sh "$server:`/linux-init-1.2.0.sh" && ssh -t "$server" 'sudo bash `/linux-init-1.2.0.sh --profile panel'
```

### 先检查，或选择其他用途

```bash
bash linux-init.sh --check
bash linux-init.sh --dry-run --profile panel
sudo bash linux-init.sh
```

在主菜单按回车进入向导。输入 `p` 快速部署面板和 Docker，`c` 检查机器，`m` 查看所有模块，`v` 看上次报告，`q` 退出。也可以直接输入 `2 3 8` 等模块编号。场景模式不调整 SSH、系统用户或网卡，也不会关闭防火墙和 SELinux。

| 向导 | 命令行参数 | 会做什么 |
|---|---|---|
| 1 | `--profile panel` | Docker + 1Panel。已有面板时只检查其服务 |
| 2 | `--profile panel-only` | 只部署面板，未安装 Docker 时部分应用功能受限 |
| 3 | `--profile core` | 设置时区、校时、安装常用工具 |
| 4 | `--profile docker` | 安装或复用本机 Docker，检查 Compose |
| 5 | `--profile web` | 基础环境 + Docker + 1Panel，网站和域名由用户在面板配置 |

`--check` 查看本机信息，`--dry-run` 只读预演。两者均不提权、不写日志或状态。普通用户可能看不到 root 的进度或服务。预演无法验证软件源、云安全组或客户端连通性。通过下载引导启动时，引导本身需要联网。

### 面板配置与排错

- **安装来源**使用 [1Panel 官方项目](https://github.com/1Panel-dev/1Panel) 的中文稳定包 `v2.6.2`，核验[各架构 SHA256](https://resource.fit2cloud.com/1panel/package/v2/stable/v2.6.2/release/checksums.txt) 和安装器摘要。支持 amd64、arm64、armv7、ppc64le、riscv64、s390x 的包选择。可用 `--panel-package /root/1panel-v2.6.2-linux-amd64.tar.gz` 指定匹配的本地包。系统依赖、Docker 和应用商店仍可能要联网。
- **安装行为**基于[官方安装器](https://github.com/1Panel-dev/installer/blob/v2/install.sh) 的临时副本适配。LinuxInit 接管 Docker、防火墙、凭据展示和健康检查。使用 `/opt/1panel`，遇到旧版、已安装或残留文件不会覆盖。`--force-step 14` 也不会重装或升级。已有安装请使用 1Panel 自带功能维护。
- **Docker** 在向导和包含面板的组合中保留现有配置，不把系统用户加入 docker 组。检测到 Docker 无法连接或 Compose 缺失时停止面板新装。可先检查 `sudo systemctl status docker` 和 `sudo docker compose version`，也可改选仅安装面板。缺少 Docker 客户端但已有 Podman、containerd 或 Docker 数据时先处理冲突。
- **端口与访问**可设置 `--panel-port 10586 --panel-user myadmin`。默认不启用防火墙或新增面板规则。`--panel-allow-ip 192.0.2.4` 仅在新装成功后向运行中的 UFW 或 firewalld 追加一条 IPv4 放行规则，请替换为实际来源。该选项不会收紧原有规则，也不管理云安全组。规则添加失败后面板仍已安装，请手工核对规则。
- **找回入口**运行 `sudo 1pctl user-info`。忘记密码用 `sudo 1pctl update password` 重置。LinuxInit 不把随机入口和密码写进自己的日志、报告或进度文件。若安装中断，先检查 `sudo systemctl status 1panel-core 1panel-agent`，确认已有数据并备份后再处理。不会自动删除半安装状态的数据。
- **无人值守**无交互终端时需为新面板单独设置 `LINUX_INIT_PANEL_PASSWORD`，建议通过自动化平台的密钥管理注入。长度为 12–30 位，须含大小写英文字母和数字，可用符号 `_!@%,.`。不要把密码写入命令行、仓库或日志。仅在目标机器的 root shell 中使用下面的示例，回车输入密码时不会回显。

```bash
read -rs -p '设置面板密码 ' LINUX_INIT_PANEL_PASSWORD && echo
export LINUX_INIT_PANEL_PASSWORD
bash linux-init.sh --profile panel --yes
unset LINUX_INIT_PANEL_PASSWORD
```

## 高级初始化

> **请先核对全量模式的影响。** 菜单 `a` 进入高级全量模式。沿用[原有决策 D3、D6、D7](需求文档.md)，仅用 `--yes` 且没有指定场景或模块时会执行全量流程。无人值守全量初始化默认关闭防火墙，在 RHEL 系还会关闭 SELinux，并默认授予新用户免密 sudo。建议加 `--keep-firewall`。使用 `--sudo-require-password` 时需提供账户密码。SSH 默认改到 TCP 22222，仅允许密钥登录，禁止 root 登录。请先保留控制台和原 SSH 会话，并在云安全组放行新端口。

**无人值守示例**（以下命令在目标机 root shell 中执行）。

```bash
# 基础环境，保留现有软件源、账户、SSH、防火墙、SELinux 和内核配置
bash linux-init.sh 2 3 8 --yes --tools basic

# 先将自己的 SSH 公钥放到 /root/deploy.pub，再创建账户并加固 SSH
bash linux-init.sh 9 11 --yes --user deploy --pubkey-file /root/deploy.pub --ssh-port 22222

# 全量初始化，保留防火墙和 SELinux，另装 Docker
bash linux-init.sh --yes --keep-firewall --user deploy --pubkey-file /root/deploy.pub --with-docker
```

以上示例按需选用。公钥文件只放公钥，不要上传私钥。需要密码时可在 Bash 中静默读取，避免把密码写进命令历史。

```bash
read -rs -p '账户密码: ' LINUX_INIT_USER_PASSWORD && echo
export LINUX_INIT_USER_PASSWORD
bash linux-init.sh 9 --yes --user deploy --sudo-require-password --pubkey-file /root/deploy.pub
unset LINUX_INIT_USER_PASSWORD
```

## 模块与常用参数

| ID | 模块 | 无人值守全量执行时的行为 |
|---:|---|---|
| 1 | 更换软件源 | 默认 mirrors.aliyun.com，支持 `--mirror`、`--skip-mirrors`。上游脚本失败记为跳过，`--strict-mirror` 会停止队列 |
| 2 | 更新系统 | apt-get dist-upgrade 或 dnf/yum upgrade，不自动执行 autoremove。可用 `--skip-update` |
| 3 | 时区与同步 | Asia/Shanghai，chrony，支持 `--timezone`、`--skip-time` |
| 4 | 主机名 | 仅指定 `--hostname` 时执行，单独管理 /etc/hosts 中的本机记录 |
| 5 | 静态 IPv4 与 Hosts | 按 `--nic`、`--hosts-entry` 写入。默认不立即激活网卡 |
| 6 | 防火墙和 SELinux | 默认关闭。用 `--keep-firewall` 跳过整个模块，或仅用 `--selinux-enforcing` 保留 SELinux 当前状态 |
| 7 | 内核参数 | `--tune mild` 按内核能力设置 BBR、队列与文件描述符限额，`aggressive` 额外调整缓冲上限、memlock 等，`off` 跳过 |
| 8 | 常用软件 | `--tools basic`、`dev` 或 `none`。批量失败会逐包重试并列出缺失项 |
| 9 | 用户和 sudo | `--user`、`--pubkey`、`--pubkey-file`、`--pubkey-url`。追加去重，保留现有公钥。默认免密 sudo，`--skip-user` 同时跳过 SSH |
| 10 | Docker | `--with-docker` 启用。已有 Docker 走镜像加速器配置，支持 `--docker-registry`。加入 docker 组相当于授予 root 权限 |
| 11 | SSH | 默认端口 22222。单独运行需已有普通账户和有效公钥，可用 `--skip-ssh` |
| 12 | NVIDIA | Ubuntu 可用 `--with-nvidia` 启用。无 GPU 则跳过。可指定 `--nvidia-driver 580-open` 和 `--with-cuda` 或 `--with-cuda=13-0` |
| 13 | 报告 | 每次刷新。仅本轮产生重启事项、无模块失败且指定 `--reboot` 时无人值守自动重启 |
| 14 | 1Panel | 必须明确选择，默认不随 `--all` 或 `--yes` 安装。执行后由模块 13 汇总 |

单独指定 `10`、`12` 或 `14` 就会执行对应模块。`--with-1panel` 或指定面板参数会选中模块 14，单独使用时只装面板。与 `--with-docker` 一起使用可加装 Docker。若明确选择 `--all --with-1panel`，将启用其他全量模块并跳过模块 6。`--profile` 不与模块编号、`--force-step`、`--all` 或 GPU 安装混用。已完成模块默认跳过，新参数不会自动重做已完成的步骤。使用 `--force-step 9` 可单独重做模块 9。修改已经完成的 sudo 策略也需要此参数。

### 网络与 SSH

```bash
bash linux-init.sh 4 5 --hostname web-01 --hosts-entry '192.168.1.100 nas-01 nas' \
  --nic 'eth0:192.168.1.10/24:192.168.1.1:223.5.5.5,119.29.29.29' \
  --nic 'eth1:10.0.0.5/24:none'
```

- 请换成实际网卡名、地址和网关。通常只给一张卡设置默认网关。每次重配 Netplan 时请列齐由脚本管理的网卡。会将原有 YAML 与新配置一起放到临时目录校验。试用超时或失败会尝试恢复磁盘文件，重启前还要检查实际链路和路由。[Netplan 试用限制](https://netplan.readthedocs.io/en/latest/netplan-try/)
- NetworkManager 已连接的网卡会修改连接配置。新连接先暂存并关闭自动连接，确认后按提示手工启用。ifupdown 已有同名静态或 DHCP 配置时，请先处理冲突。
- 公钥 URL 只接受公网 HTTPS 域名，使用检查过的 IPv4 直连，不跟随重定向。内网请使用公钥文件。SSH 加固要求可登录的普通账户、正确的属主及权限（目录 700、文件 600）和可解析的普通公钥。
- SSH 会检查端口占用、原始语法、目标配置和监听状态。启用 ssh.socket 的机器保留该机制。发现独立 nftables 服务时会中止 SSH 改动，避免猜测自定义规则。失败会尝试恢复 SSH 配置，已新增的防火墙或 SELinux 端口许可需要单独检查。
- 修改后保留原会话，新开终端执行 `ssh -p 22222 deploy@服务器地址` 并验证 `sudo -v`。云安全组、外部防火墙、PAM、定制登录限制和私钥是否匹配都需要从客户端确认。
- RHEL 9/10 及对应的部分衍生版关闭 SELinux 会用 grubby 写入启动参数 `selinux=0`。恢复时要考虑重新打标，请先阅读 [Red Hat SELinux 状态切换说明](https://docs.redhat.com/en/documentation/red_hat_enterprise_linux/9/html/using_selinux/changing-selinux-states-and-modes_using-selinux)。

### GPU 服务器

```bash
bash linux-init.sh 12 --yes --with-cuda
# 驱动安装后按提示重启，再执行
bash linux-init.sh 12
```

使用 ubuntu-drivers 的硬件匹配列表和推荐包，安装后只锁定所选驱动元包。锁定可能推迟更新，可执行 `apt-mark showhold` 核对，按需 `apt-mark unhold 包名`。自动匹配参考 [CUDA 对应驱动分支表](https://docs.nvidia.com/cuda/cuda-toolkit-release-notes/index.html)和 [GPU 架构支持范围](https://docs.nvidia.com/datacenter/tesla/drivers/610/cuda-toolkit-driver-and-architecture-matrix.html)。仓库须有对应版本的包，Secure Boot 机器可能需要注册 MOK。检测到正在运行的 Docker 时，配置 NVIDIA 容器运行时可能重启 Docker。

## 分发、备份与排错

- **源码方式**在仓库根目录运行 `bash linux-init.sh`，需保留 [lib](lib) 和 [vendor](vendor) 两个目录。两个 LinuxMirrors 脚本来自 [vendor](vendor/README.md)。`./build.sh` 会核对上游副本、内嵌到 dist、逐个解包比对并更新 [init.sh](init.sh) 的预期 SHA256。请将引导和单文件一起发布。
- **下载引导**适用于已发布的同一版本。先审查可信的 `init.sh`，再运行 `bash init.sh`。需要 curl 或 wget、CA 证书和 sha256sum。默认从 main 下载，校验后保存到 `~/linux-init.sh`，非 root 经 sudo 启动。可设置 `LINUX_INIT_VERSION`、`LINUX_INIT_DEST` 或从可信来源取得的 `LINUX_INIT_SHA256`。下载失败不会覆盖原文件或自动执行缓存。引导本身需要联网，即使传入 `--dry-run` 也会下载到临时目录。
- **状态与恢复**见 `/var/lib/linux-init/state.env`、`/var/log/linux-init/last-report.txt` 和 `/root/linux-init-backup/<时间戳-PID>/`。备份覆盖脚本修改的主要配置，不包含整机快照、已安装软件和账户密码。升级、改网或改登录方式前建议保留快照或带外控制台。
- **退出码**为 0 正常结束（可能有跳过或待验证项）、10 权限不足、11 运行环境不支持、12 预检或状态写入失败、13 参数或凭据不合法、20 模块执行失败。
- **适配目标**为使用 systemd 的 Ubuntu、Debian 和 RHEL 系（Rocky、AlmaLinux、CentOS Stream 等），要求 Bash 4+ 和 GNU 工具。衍生版、已停止维护的版本与专用镜像需单独验证。容器只允许预演和隔离测试。

旧版用户仍可从 [v1.1.0 发布页](https://github.com/weisunit/LinuxInit/releases/tag/v1.1.0) 获取原版脚本和校验文件。以下命令固定启动旧版菜单，不支持新场景。

```bash
LINUX_INIT_VERSION=v1.1.0 bash <(curl -fsSL https://raw.githubusercontent.com/weisunit/LinuxInit/v1.1.0/init.sh)
```

## 开发验证

```bash
./build.sh --check
bash tests/run.sh
shellcheck -x linux-init.sh init.sh build.sh tests/*.sh dist/linux-init.sh
```

[容器集成测试](tests/container.sh)会创建测试用户、运行临时 sshd、写入容器的网络配置，并注入服务重载失败。仅在一次性容器中运行，不发布端口，不挂载宿主机的 /etc。可将镜像替换为 debian:12。

```bash
docker run --rm -v "$PWD:/src:ro" -w /src ubuntu:26.04 bash -ec '
  apt-get update
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    openssh-server openssh-client sudo iproute2 netplan.io util-linux
  bash tests/run.sh
  bash tests/container.sh --disposable
'
```

该测试替代了 systemctl 调用。真实 systemd、ssh.socket、重启、网络切换、SELinux、Docker 引擎及 GPU 安装仍需用虚拟机或物理机验收。

### 1Panel 集成验证

`bash tests/run.sh` 会验证场景、失效处理与防火墙命令。安装 Python 3 后还会通过伪终端测试向导和凭据隔离。[真包测试](tests/panel-container.sh) 仅在一次性无网络容器中运行，不映射端口。准备一个含 Bash、systemd 工具、procps、iproute2、curl、ca-certificates、tar、gzip 和 util-linux 的 Debian 测试镜像。将本机架构对应的官方压缩包保存到仓库外。

```bash
docker run --rm --network none -v "$PWD:/src:ro" -w /src \
  -v "/绝对路径/官方安装包.tar.gz:/panel.tar.gz:ro" \
  linuxinit-test bash tests/panel-container.sh --disposable /panel.tar.gz
```

此测试使用 systemctl 替身启动真实的核心及代理进程，并验证登录入口 HTTP 响应、密码脱敏和重复执行。在实际服务器上仍需验证 systemd 开机启动、Docker 安装、外部访问策略与重启恢复。
