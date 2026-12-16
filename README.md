# WeKnora 共用电脑版离线安装包（不依赖 Docker）

一台内网 Windows 装一次，**多个 Windows 账号各用各的数据**：WeKnora 由 DSH 在后台拉起，
只做知识库 API 引擎，**不对用户提供页面**（仅保留只监听本机的维护页）。
不需要 Docker、PostgreSQL、Redis、Python、Node，也不需要开服务或防火墙。

## 结论先行

> **安装包已产出（v13，当前交付）**：`dist\WeKnora-Lite-Setup-v0.9.1-mcp2.exe`（1.38 GB，
> SHA256 `501a6fafca3ab0e1600070a5eb883db743e55a225ae115cbc38d5cc35a3399ed`）。
> 内含 WeKnora Lite + docreader（WSL 发行版 2.58 GB + WSL 运行时 351 MB）+ 安装脚本
> + 分词词典 `dict\`（修复换机启动 panic）+ DSH 插件 0.5.1 + MCP 接入 bundle 模板；
> 首次安装若启用了 WSL 功能会要求重启一次，重启后自动继续导入。
> 构建过程与已知缺口见 [`docs/构建记录-v0.9.1.md`](docs/构建记录-v0.9.1.md)。

> **Linux 共享版首版包**：`dist\WeKnora-Linux-x86_64-v0.9.1-offline.run`
> （root 安装，一套标准版共享实例，含专用 Docker 引擎和离线镜像）。安装说明见
> [`installer/linux/docs/README-Linux.md`](installer/linux/docs/README-Linux.md)，方案见
> [`docs/Linux-标准版共享部署方案.md`](docs/Linux-标准版共享部署方案.md)。
> 这是面向 openEuler 24.03 x86_64 的首版试用包；compose 栈、开户、重启持久化已在
> Linux 容器环境验证，完整的 systemd/专用 Docker 安装流程仍需目标机实测。

> **Windows 共享版首版包**：`dist\WeKnora-Shared-Setup-v0.9.1.exe`
> （WSL2 + 同一套标准版镜像，一台 Windows 机器上一套共享实例，所有 Windows 用户
> 通过 127.0.0.1 访问）。安装说明见
> [`installer/windows-shared/docs/README-WindowsShared.md`](installer/windows-shared/docs/README-WindowsShared.md)。
> 这是新包，不是原来的 WeKnora Lite 每用户安装包；Linux 共享版的 Docker 栈已在
> WSL 中实测，Windows 安装器的 WSL 导入、启动任务和跨用户端口转发仍需目标机实测。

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
│  ├─ Linux-Docker方案设计.md        Linux 目标：离线 .run 包、每用户 rootless Docker、数据目录
│  ├─ Linux-标准版共享部署方案.md     需要共享空间时：root 安装、单实例标准版、系统级 Docker
│  └─ 服务器模式-方案设计.md        备选：一台机器当服务器，多人浏览器访问（已存档）
├─ build\
│  ├─ build-lite-windows.ps1       一键构建：前端 → Go(CGO) → payload → 安装包
│  ├─ build-linux-package.sh       Linux 离线包构建（需 Docker 构建机）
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
   ├─ linux\                       Linux 共享标准版安装包源（compose/脚本/systemd/文档）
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

## 五步走

```powershell
# 1. 构建机（Win x64，联网）：Go 1.26 + MSYS2 mingw-w64 gcc + Node 22 + Inno Setup 6.3
#    详见 docs\构建手册.md

# 2. 取源码
git clone --depth 1 https://github.com/Tencent/WeKnora.git D:\src\WeKnora

# 3. 出包
cd D:\weknora
.\build\build-lite-windows.ps1 -SourceDir D:\src\WeKnora -Version v0.9.1

# 4. 目标机：管理员运行 dist\WeKnora-Lite-Setup-v0.9.1.exe

# 5. 每个 Windows 账号首次用 DSH 时自动拉起（无弹窗、无页面）
```

## 状态与风险

已做：

- 九个 PowerShell 脚本通过语法解析；配置模板渲染、占位符完整性、脚本编码（UTF-8 with BOM）已校验；
- `provision.ps1` 用模拟 WeKnora API 实跑：注册→登录→建 Key→落盘→二次运行幂等跳过，均通过；
- DSH 插件已安装并激活（`application: applied`），工具注册成功；未装 WeKnora 时
  `knowledge_bases` 返回明确错误（已实测），真实链路待目标机联调；
- `model-config.ps1` 用模拟推理服务实跑通过：正常路径生成 `builtin_models.yaml`（实测 1024 维）、
  维度不符与模型缺失两种情况都能正确失败退出；
- 安装器 `.iss` 结构做过静态检查（section、`{code:}`、`{#define}` 引用一致）。

未做（本机无 Go/Node/Inno Setup、外网受限）：

- **安装器未编译过**，Go 二进制未构建过——首次出包请按《构建手册》第 5 节逐项校验；
- 最大的一条待验证假设：**`ENV_FILE` 环境变量确实让 Lite 读取用户目录里的配置**（官方文档写明支持，
  但必须实测 DB 是否落在用户选定目录）。

主要边界见 [`docs/方案设计.md`](docs/方案设计.md) 第 8 节：首次注册账号、数据目录不能放网络盘、
未签名 exe 可能被杀软拦、多人同时在线时每人一份内存。

**复杂 PDF 是硬约束**：Lite 不带 PDF 解析器，必须外接 docreader（推荐跑在 WSL2 或内网 Linux），
否则 PDF 上传直接失败。选型与落地步骤见 [`docs/docreader-接入方案.md`](docs/docreader-接入方案.md)。
