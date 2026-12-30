# LinuxInit 1.1.0

给新装 Linux 服务器做初始化。保留 13 个编号模块，支持交互菜单、指定模块、无人值守和重启后续跑。主脚本使用 Bash，实际配置需要 root 和正在运行的 systemd。

> **公网机器请先读。** 沿用[原有决策 D3、D6、D7](需求文档.md)，无人值守全量运行会关闭防火墙，在 RHEL 系还会关闭 SELinux，并默认授予新用户免密 sudo。建议加 `--keep-firewall` 保留两者。需要 sudo 密码时加 `--sudo-require-password` 并提供账户密码。SSH 默认改到 TCP 22222，仅允许密钥登录，禁止 root 登录。请先保留控制台和原 SSH 会话，并在云安全组放行新端口。

## 快速开始

**一键进入交互菜单（固定 v1.1.0）**。在目标 Linux 机器的 Bash 终端中执行。引导会校验主脚本的 SHA256，保存到 `~/linux-init.sh`，非 root 用户通过 sudo 启动。

```bash
LINUX_INIT_VERSION=v1.1.0 bash <(curl -fsSL https://raw.githubusercontent.com/weisunit/LinuxInit/v1.1.0/init.sh)
```

如需先看计划，在命令末尾追加 `--dry-run`。如果无法访问 GitHub Raw，可从 [v1.1.0 发布页](https://github.com/weisunit/LinuxInit/releases/tag/v1.1.0) 下载 `linux-init.sh` 和 `SHA256SUMS`。

从当前仓库拿到 [dist/linux-init.sh](dist/linux-init.sh) 即可使用，上传时只需要这一个文件。换源、升级和安装软件仍需要访问相应仓库。建议先在目标机查看计划。

```bash
bash linux-init.sh --version
bash linux-init.sh --help
bash linux-init.sh --dry-run --keep-firewall --user deploy --with-docker
```

主脚本的 `--dry-run` 按无人值守默认值显示计划，不提权、不下载、不写状态、日志或系统配置。可在容器内预览。普通用户可能读不到 root 的进度记录。预演无法证明软件仓库可用或远端 SSH 可达。

**第一次安装建议从菜单选择。** 在目标机上切换到 root，再运行已审查的脚本。

```bash
sudo -i
bash /root/linux-init.sh
```

输入 `2 3 8` 只执行更新、时间和软件安装。输入 `a` 全部执行，`v` 查看上次报告，`q` 退出。交互时直接回车会拒绝关闭防火墙、授予免密 sudo、应用 SSH 改动、立即激活网卡和重启。拒绝免密授权会跳过用户模块，若要配置密码 sudo 请在启动时加 `--sudo-require-password`。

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

单独指定 `10` 或 `12` 就会执行对应的可选模块。`--yes` 不指定模块等价于无人值守全量执行。`--all` 选择全部模块但保留交互，除非同时传入 `--yes`。已完成模块默认跳过，新参数不会自动重做已完成的步骤。使用 `--force-step 9` 可单独重做模块 9。修改已经完成的 sudo 策略也需要此参数。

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

- **源码方式**在仓库根目录运行 `bash linux-init.sh`，两个 LinuxMirrors 脚本来自 [vendor](vendor/README.md)。`./build.sh` 会核对上游副本、内嵌到 dist、逐个解包比对并更新 [init.sh](init.sh) 的预期 SHA256。请将引导和单文件一起发布。
- **下载引导**适用于已发布的同一版本。先审查可信的 `init.sh`，再运行 `bash init.sh`。需要 curl 或 wget、CA 证书和 sha256sum。默认从 main 下载，校验后保存到 `~/linux-init.sh`，非 root 经 sudo 启动。可设置 `LINUX_INIT_VERSION`、`LINUX_INIT_DEST` 或从可信来源取得的 `LINUX_INIT_SHA256`。下载失败不会覆盖原文件或自动执行缓存。引导本身需要联网，即使传入 `--dry-run` 也会下载到临时目录。
- **状态与恢复**见 `/var/lib/linux-init/state.env`、`/var/log/linux-init/last-report.txt` 和 `/root/linux-init-backup/<时间戳-PID>/`。备份覆盖脚本修改的主要配置，不包含整机快照、已安装软件和账户密码。升级、改网或改登录方式前建议保留快照或带外控制台。
- **退出码**为 0 正常结束（可能有跳过或待验证项）、10 权限不足、11 运行环境不支持、12 预检或状态写入失败、13 参数或凭据不合法、20 模块执行失败。
- **适配目标**为使用 systemd 的 Ubuntu、Debian 和 RHEL 系（Rocky、AlmaLinux、CentOS Stream 等），要求 Bash 4+ 和 GNU 工具。衍生版、已停止维护的版本与专用镜像需单独验证。容器只允许预演和隔离测试。

## 开发验证

```bash
./build.sh --check
bash tests/run.sh
shellcheck -x linux-init.sh init.sh build.sh tests/*.sh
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
