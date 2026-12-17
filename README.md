# WeKnora 离线安装包（Windows Lite / Windows 共享 / Linux 共享）

当前仓库交付三种离线安装形态：

- **Windows Lite**：一台内网 Windows 机器安装一次，每个 Windows 账号一个独立实例，
  不依赖 Docker；WeKnora 由 DSH 在后台拉起，只做知识库 API 引擎。
- **Windows 共享标准版**：WSL2 + 标准版 Docker 栈，一台 Windows 机器一套共享实例，
  所有 Windows 用户通过 Web UI 访问。
- **Linux 共享标准版**：专用 rootful Docker + systemd，一套标准版共享实例；提供
  openEuler 24.03 x86_64/aarch64 包，以及麒麟 V10 x86_64/ARM64 试用包。

## 当前产物

| 形态 | 包 | SHA256 |
|---|---|---|
| Windows Lite（v13） | `dist\WeKnora-Lite-Setup-v0.9.1-mcp2.exe` | `501a6fafca3ab0e1600070a5eb883db743e55a225ae115cbc38d5cc35a3399ed` |
| Windows 共享（自签名） | `dist\WeKnora-Shared-Setup-v0.9.1.exe` | `4068ab99a93097f9bd9f9e88d0013a385e14879b9103acf995f1098a73cfd705` |
| Linux 共享 openEuler x86_64 | `dist\WeKnora-Linux-x86_64-v0.9.1-offline.run` | `24e12c115975d467e9a0d7d214ee7eb410939f8de9858463be78c5754c60711b` |
| Linux 共享 openEuler aarch64 | `dist\WeKnora-Linux-aarch64-v0.9.1-offline.run` | `c7ccac5add5f27ae2068b25ee395a97b97ea2eb3af1c70e370bc6d53d2a5c36c` |
| Linux 共享 麒麟 V10 x86_64 试用 | `dist\WeKnora-Linux-x86_64-KylinV10-v0.9.1-offline.run` | `540ab27abf88b484769791b179e050382a5ef86da9905901e15b42aeca206bff` |
| Linux 共享 麒麟 V10 ARM64 试用 | `dist\WeKnora-Linux-aarch64-KylinV10-v0.9.1-offline.run` | `80bc61b8c2d1f00ecaa1add888f95a0097dfb3e8debc1c8eca5eae80f39ca331` |

Linux/Windows 共享包在 `dist` 同目录有对应的 `.sha256` 校验文件。Lite 当前 v13 包的
构建与校验信息见 [`docs/构建记录-v0.9.1.md`](docs/构建记录-v0.9.1.md)。

> **Windows Microsoft 账户注意**：当前表中的 Windows 共享包仍是“Windows 服务”
> 模式；实测绑定 Microsoft 账户的 Windows 用户不能作为 Windows 服务登录
> （事件 7038/1326）。这类机器请先运行
> `dist\Repair-WeKnoraUseTask.cmd` 把现有安装切换为无密码 S4U 计划任务；
> 双模式安装包（Microsoft 账户自动用 S4U 任务、本地/域账户用服务）正在重建。
本次 Windows/Linux 全部目标的重新构建和打包内容检查见
[`docs/安装包打包流程验证记录-2026-12-17.md`](docs/安装包打包流程验证记录-2026-12-17.md)。
麒麟 V10 SP1 的 KYSEC 安装拦截修复见
[`docs/麒麟V10-KYSEC安装修复-2026-12-17.md`](docs/麒麟V10-KYSEC安装修复-2026-12-17.md)。
随后的 runc/5.4 内核兼容问题修复见
[`docs/麒麟V10-runc-1.3.5兼容修复-2026-12-17.md`](docs/麒麟V10-runc-1.3.5兼容修复-2026-12-17.md)。
Windows 同版本重新安装未刷新 WSL 程序文件的修复见
[`docs/Windows-同版本升级刷新WSL程序-2026-12-17.md`](docs/Windows-同版本升级刷新WSL程序-2026-12-17.md)。
麒麟 V10 的安装脚本执行、KYSEC 预标记和 runner 收尾修复见
[`docs/麒麟V10-安装脚本与KYSEC预标记修复-2026-12-17.md`](docs/麒麟V10-安装脚本与KYSEC预标记修复-2026-12-17.md)。
Windows 多用户共享中安装账户注销后新用户无法访问的问题曾尝试计划任务触发修复，
现改为 Windows 服务方式，见
[`docs/Windows-共享服务化改造-2026-12-18.md`](docs/Windows-共享服务化改造-2026-12-18.md)。

- Windows 共享版安装说明：
  [`installer/windows-shared/docs/README-WindowsShared.md`](installer/windows-shared/docs/README-WindowsShared.md)。包内含
  WSL2 启动任务、`host.docker.internal` 动态映射，以及把 Windows 本机 LM Studio 的
  `1234` 端口桥接到 WSL 的启动逻辑（LM Studio 可以只监听 `127.0.0.1:1234`）。
  同版本重新安装会原地刷新 WSL 内 `/opt/weknora` 程序文件，保留数据目录和已加载镜像。
- Linux 共享版安装说明：
  [`installer/linux/docs/README-Linux.md`](installer/linux/docs/README-Linux.md)。包内含
  `weknora-host-bridge.service`，把 Docker `host-gateway` 的 `1234` 转发到 Linux
  宿主机的 `127.0.0.1:1234`；安装器会自动选择 cgroup v1/v2 驱动，识别麒麟
  KYSEC 执行控制并给自有文件加 exec 信任标记（不关闭 KYSEC），同时对
  SELinux 给出预检提示。麒麟 V10 SP1 ARM64 现场的 KYSEC 脚本执行拦截已加入
  适配，仍待目标机复验。
- Linux 方案与支持矩阵：
  [`docs/Linux-标准版共享部署方案.md`](docs/Linux-标准版共享部署方案.md)。

## Lite 版说明

用 WeKnora 官方 **Lite 单二进制**（SQLite + 内存队列 + 自带前端）做载体，
配一个**按 Windows 用户启动**的 PowerShell 启动器：

- 安装器（管理员）只把程序放进 `C:\Program Files\WeKnora Lite`，建公共快捷方式；
- 每个 Windows 账号首次被 DSH 拉起 → 静默建实例（默认数据目录 + 随机密钥）→ 后台起服务（只监听 `127.0.0.1`）→ 自动预置模型 → 自动开户（API Key 落 `credentials.json`）；
- 换账号登录 = 另一份数据库、另一个目录、另一个端口，进程级隔离。

为什么不装成一个 Windows 服务共用：服务以 SYSTEM 运行，**无法知道浏览器那边是哪个 Windows 用户**；
而且 Lite 是**单空间**，没有"每个账号一个存储根"的能力（那是标准版的多空间 + 每空间存储后端）。
每用户一个进程是最简单也最彻底的隔离方式。

## 目录

```
D:\weknora
├─ README.md
├─ docs\
│  ├─ 方案设计.md                  当前方案：DSH 无头引擎（架构、边界、验收）
│  ├─ 构建手册.md                  构建机准备、构建命令、产物校验
│  ├─ 运维手册.md                  装机后：维护菜单、模型、备份、排障
│  ├─ docreader-接入方案.md         复杂 PDF 怎么解析：docreader 放哪、怎么接、参数与验收
│  ├─ 气隙单机部署.md               完全离线：离线总包、WSL 预烤、模型与内存预算
│  ├─ 模型接入约定.md               推理服务已就绪时：端点/模型名/维度怎么给 WeKnora
│  ├─ 安装与使用手册.md             完整安装流程、排障、用户使用与常见问题
│  ├─ Linux-Docker方案设计.md        Linux 旧方案：离线 .run、每用户 rootless Docker（未采用/存档）
│  ├─ Linux-标准版共享部署方案.md     当前 Linux 共享方案：root 安装、单实例标准版、系统级 Docker
│  └─ 服务器模式-方案设计.md        备选：一台机器当服务器，多人浏览器访问（已存档）
├─ build\
│  ├─ build-lite-windows.ps1       一键构建：前端 → Go(CGO) → payload → 安装包
│  ├─ build-linux-package.sh       Linux 离线包构建（需 Go；镜像可来自缓存或 Docker 构建机）
│  ├─ build-windows-wsl-package.ps1 Windows 共享包构建（WSL2 + Inno Setup）
│  ├─ build-docreader-rootfs.ps1   制作 docreader 的 WSL rootfs（PDF/Office 解析）
│  ├─ fetch-tools.ps1              下载 Go / Node / w64devkit 到 .tools\
│  ├─ patch-xlsx.cjs               网络受限时将前端 xlsx 固定到镜像可用的 0.18.5
│  └─ docreader\start.sh           docreader 在 WSL 里的启动脚本
├─ dsh-plugin\                     DSH 插件：拉起 WeKnora + 12 个工具 + 主界面管理页
│  ├─ index.js                     生命周期、工具与同源管理接口（不依赖 @deepseek-ai 包）
│  ├─ client.js                    左侧"知识库"入口 → 中央区域页面（建库/上传/删除/自动刷新）
│  ├─ cordis.patch.yml             插入插件行与默认配置
│  ├─ locale\                      插件面板标题/描述（en / zh）
│  └─ docs\DETAIL.md               插件详情页
├─ mcp-bundle\weknora-mcp\         MCP 接入 bundle：把 WeKnora 的 MCP 端点挂进 DSH（只读检索/问答/wiki）
│  ├─ cordis.patch.yml             插入 @deepseek-ai/dsh-mcp-client（含端点 token，不进版本库）
│  ├─ locale\  icon.svg  README.md 插件面板标题/描述/图标/说明
│  └─ （生成步骤见其 README）
└─ installer\
   ├─ weknora-lite.iss             安装器（维护菜单、停实例、覆盖升级）
   ├─ linux\                       Linux 共享版安装包源（compose/脚本/systemd/hostbridge/文档）
   ├─ windows-shared\              Windows/WSL2 共享标准版安装器、脚本和文档
   ├─ config\builtin_models.yaml   可选：预置模型
   ├─ scripts\                     用户会话里执行的脚本
   │  ├─ user-start.ps1            无头启动 + 模型预置 + 自动开户
   │  ├─ provision.ps1             注册/登录/建 API Key（幂等）
   │  ├─ open-maintenance.ps1      打开仅本机的维护页
   │  ├─ user-stop.ps1             停止当前账号实例
   │  ├─ user-backup.ps1           备份当前账号数据
   │  ├─ user-reset.ps1            重置（换目录/清空）
   │  ├─ admin-cleanup.ps1         安装/卸载前停掉所有实例
   │  ├─ model-config.ps1          探测模型并生成 builtin_models.yaml
   │  ├─ mcp-endpoint.ps1          建只读 MCP 端点并渲染 DSH 侧 bundle（幂等）
   │  ├─ model-dedupe.ps1          清理重复注册的同名模型记录
   │  ├─ user-move-data.ps1        迁移知识库数据目录（带回滚）
   │  ├─ models.defaults.json      IT 填一次：端点 + 模型名
   │  ├─ _common.ps1               公共函数
   │  └─ .env.lite.template        每用户配置模板
   └─ server-mode\                 备选形态的脚本（不打进默认安装包）
```

## Lite 版构建五步走

```powershell
# 1. 构建机（Win x64，联网）：Go 1.27.5 + w64devkit 2.12.0 + Node 22.24.0 + Inno Setup 6.7.3
#    详见 docs\构建手册.md

# 2. 取源码
git clone --depth 1 https://github.com/Tencent/WeKnora.git D:\src\WeKnora

# 3. 出包
cd D:\weknora
.\build\build-lite-windows.ps1 -SourceDir D:\src\WeKnora -Version v0.9.1

# 4. 目标机：管理员运行 dist 下当前 Lite 安装包（当前交付为 …-mcp2.exe）

# 5. 每个 Windows 账号首次用 DSH 时自动拉起（无弹窗、无页面）
```

## 共享版构建

Linux 共享包要求构建机有 Go；Docker 镜像可以使用缓存，也可以从可联网的 Docker
构建机拉取。openEuler 通用包和麒麟 V10 试用包分别按 x86_64/aarch64 构建：

```bash
./build/build-linux-package.sh --arch x86_64
./build/build-linux-package.sh --arch aarch64
# 麒麟 V10 包必须显式覆盖 runc（使用 runc 1.3.5）
./build/build-linux-package.sh --arch x86_64 --flavor KylinV10 --runc /path/to/runc.amd64
./build/build-linux-package.sh --arch aarch64 --flavor KylinV10 --runc /path/to/runc.arm64
```

麒麟 V10 不能用 Docker 29.7.2 自带的 runc 1.4.3：runc 1.3.6+ 在旧内核上屏蔽
`/proc/acpi` 时会因 tmpfs 的 `nr_blocks/nr_inodes` 参数被拒绝。当前包固定使用
runc v1.3.5：x86_64 SHA256
`66fa8390be8fb3b23dfbb60c767368bb5b51f1acfa88692bbff1a82953d4d9e9`，arm64
SHA256 `bd843d75a788e612c9df286b1fa519a44fcbb7a7b8d01e2268431433cc7c718c`
（[官方发布](https://github.com/opencontainers/runc/releases/tag/v1.3.5)）。

Windows 共享包需要 Inno Setup，构建命令见
[`build/build-windows-wsl-package.ps1`](build/build-windows-wsl-package.ps1)；
当前 `dist` 中的 Windows 共享包已经使用自签名证书签名。

## 当前验证状态

- **Lite 版**：当前 v13 安装包已产出，SHA256 见上表；包含 WeKnora Lite、docreader、
  分词词典、DSH 插件和 MCP bundle。构建过程、各版本验证和已知问题见
  [`docs/构建记录-v0.9.1.md`](docs/构建记录-v0.9.1.md)。
- **Windows 共享版**：本机安装实例已验证端口转发、5 个容器、Web UI、
  文档解析、LM Studio 桥接和 WSL 重启恢复；Windows 共享实例现已从计划任务
  改为真正的 Windows 服务 `WeKnoraSharedService`（安装时需要输入安装账户的
  Windows 密码），不再依赖安装账户保持登录。当前安装包已重新签名。新机器上的干净
  安装流程仍建议按
  [`README-WindowsShared.md`](installer/windows-shared/docs/README-WindowsShared.md)
  做一次验收。同版本重新安装现在会原地刷新 WSL 内 `/opt/weknora` 程序文件和
  启动脚本，修复旧发行版残留脚本导致 `host.docker.internal` 回退到
  `172.30.0.1` 的问题。计划任务已替换为 Windows 服务；首次服务化安装在目标机
  暴露 Microsoft 账户 `.\user` 登录名不被服务管理器接受的问题，现已改为优先
  `计算机名\用户名`、失败时尝试 `MicrosoftAccount\<邮箱>`，并支持服务登录失败
  后重试密码；另提供修复脚本处理已装但未启动的实例。安装账户注销后新用户
  访问路径仍待按新服务方式做最终验收。
- **Linux 共享版**：compose 栈与 Linux 主机 LM Studio 桥接已在 WSL/Docker 环境验证；
  完整的 systemd/专用 Docker 安装流程仍需在 openEuler 24.03 或麒麟 V10 目标机实测。
- **麒麟 V10 x86_64/ARM64 试用包**：已构建 x86_64/aarch64 包。现场麒麟 V10 SP1
  ARM64（内核 5.4.18、页大小 4096）已发现 KYSEC 执行控制拦截
  `/opt/weknora/scripts/prepare-docker.sh` 的 systemd 203/EXEC 问题；安装器已加入
  SP1 KYSEC 格式识别、自有文件 exec 信任标记和 `/bin/bash` 启动回退。修复后容器
  创建又遇到 runc 1.4.3 在 5.4 内核上屏蔽 `/proc/acpi` 的 `EINVAL` 问题；麒麟包
  已改用 runc 1.3.5。现场随后确认安装成功，但安装脚本曾被 KYSEC 拦截、成功后
  runner 又误执行 payload 标记行；现已改为用 bash 启动内部安装脚本、成功即退出，
  并支持在 KYSEC 软模式/关闭时预先打标。完整安装、容器 KYSEC 策略和 64K 页内核
  仍待目标机复验。

Lite 版的主要边界见 [`docs/方案设计.md`](docs/方案设计.md) 第 8 节：首次注册账号、
数据目录不能放网络盘、未签名 exe 可能被杀软拦、多人同时在线时每人一份内存。

**复杂 PDF**：当前 v13 Lite 安装包已包含 docreader 的 WSL 发行版（见构建记录），
可直接解析 PDF/Office；只有当自行裁剪或重新构建的 Lite 包未带 docreader 时，才需要按
[`docs/docreader-接入方案.md`](docs/docreader-接入方案.md) 外接。Linux/Windows 共享
标准版本身已包含 docreader。
