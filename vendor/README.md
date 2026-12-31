# vendor/ — 第三方脚本本地集成

linuxmirrors 官方脚本的固化副本，由主脚本在运行时直接调用（**不在线拉取**，软件包和仓库访问仍需联网）。

| 文件 | 官网别名 | 下载来源 | 下载日期 | 官方版本（脚本头 Modified） | sha256 |
| --- | --- | --- | --- | --- | --- |
| ChangeMirrors.sh | main.sh | https://linuxmirrors.cn/main.sh | 2026-12-30 | 2026-12-24 | `4cfb0db97c023c0affb434649aa8803b48639a03222854a4848b58a3261b8ff0` |
| DockerInstallation.sh | docker.sh | https://linuxmirrors.cn/docker.sh | 2026-12-30 | 2026-12-15 | `1c381ea1bbfbfe385424cbeb629b66b45328a82453e68a4aa6d0c12e8f10fcd8` |

2026-12-30 交叉校验通过。两个官网文件与上游 GitHub 的 Git blob 一致，依次为 `8e867f9b278fc79de8731ac790b6b62c7cf4d26e`、`f9a6e54ebdb3d7318aae03053e10345b961d9f7d`。

约定：

- 本目录脚本为上游**原样拷贝，不做任何修改**；常规配置通过命令行参数传入。新装 Docker 时，LinuxInit 在私有临时目录内生成运行副本，跳过上游的两处卸载/自动清理调用，匹配次数异常则停止。更改现有 Docker 加速器时使用原脚本。
- 升级流程：官网重新下载 → `shasum -a 256` 核对 → diff 审查变更 → 更新上表 → 重新执行 `build.sh` 打包；
- 上游项目：https://github.com/SuperManito/LinuxMirrors （文档：https://linuxmirrors.cn）
