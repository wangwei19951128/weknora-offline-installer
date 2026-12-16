# Linux 部署方案：离线单包 + 每个系统用户一份 rootless Docker 实例

> **注意：这是“无需共享空间”的备选方案。** 新需求要求使用 WeKnora 自带的共享空间/组织
> 共享能力，且倾向 root 安装后供所有系统用户使用；该场景必须使用标准版的一份共享实例，
> 见 [Linux 标准版共享部署方案](Linux-标准版共享部署方案.md)。本文件保留作为单用户/无共享
> 场景的参考。

> 状态：**设计稿，尚未实现、未实跑**。目标版本 v0.9.1，与现有 Windows 安装包保持
> 同一套 WeKnora Lite 引擎和 DSH 使用方式。
>
> 目标场景：干净的 Linux 机器、无外网、无 Docker；一台机器可能有多个 Linux 系统用户；
> 每个用户自己选数据目录，只通过 DSH 使用 WeKnora。

---

## 1. 结论

**一个按 CPU 架构区分的自解压离线安装包 `.run`，内含静态 Docker 引擎、rootless 运行依赖、
离线镜像和安装/启动脚本；装一次程序，每个 Linux 用户首次使用时选目录，启动一份只属于
该用户的 rootless Docker 实例。**

- 包格式：`WeKnora-Linux-x86_64-v0.9.1-offline.run`（x86_64 与 aarch64 各出一个，
  不追求跨架构通用）。`.run` 是 shell 自解压头 + 内嵌 `payload.tar.zst`，等价于
  “`payload.tar.zst` + `install.sh`”，是单文件分发与可审计性的折中。
- 不生成 `.deb` / `.rpm`：它们只能覆盖单一发行版族，且要求目标机有对应的包管理器和
  依赖源，和“干净系统、一个包覆盖多种发行版”的目标冲突。
- 程序级安装（需要 root 一次）：把引擎和离线镜像放到 `/opt/weknora`，配置一次
  rootless Docker 所需的内核/子 UID 前提，安装 `weknora` 命令。**不建全局常驻守护进程、
  不建共享数据目录**。
- 用户级启动（日常不需要 root）：`weknora init --data-dir <目录>` 后，以当前用户启动
  自己的 `dockerd`（rootless），用 Docker Compose 拉起 WeKnora Lite 和 docreader。
- 应用数据全部绑定挂载到用户选择的目录；程序、镜像和可重建的引擎状态不放在数据目录里
  （等价于 Windows 的“程序在 Program Files、数据在用户目录”）。
- 镜像里的引擎仍是 **WeKnora Lite**（SQLite + 内存队列 + 内嵌前端），不是标准版
  Postgres + Redis 栈：数据库结构、配置项、开户、模型预置、MCP 接入都能沿用 Windows
  已有实现，资源占用也小得多。

---

## 2. 需求对应

| 需求 | 方案 |
|---|---|
| 用 Docker | 每个用户一个 rootless `dockerd`，用 Compose 拉起 Lite 镜像 + 官方 docreader 镜像 |
| 和 Windows 保持一致 | 同一个 Lite 引擎、同一套 SQLite 数据、同样的 HTTP 接口 / API Key / DSH 插件；脚本从 PowerShell 移植为 POSIX sh |
| 适配 Linux 系统用户 | 以 UID 为界：每个用户独立的 daemon、socket、Compose 项目、端口、密钥、数据目录 |
| 用户选目录后启动 | `weknora init --data-dir <绝对路径>`；DSH 左侧“知识库”页面首次使用时要求选择目录，未选不启动 |
| 所有数据持久化到所选目录 | SQLite、上传文件、配置、密钥、日志、备份、凭据都绑定挂载到所选目录；Docker 镜像缓存属于可重建依赖，见 §5.3 |
| 干净系统、依赖随包 | 静态 Docker / rootless 工具 / Compose、离线 OCI 镜像、docreader 镜像、脚本全部进包；不依赖目标机 Docker、glibc 版本、Python、Node |
| 多发行版同一个包 | 在支持矩阵内可以；内核能力、子 UID 映射需要 root 一次性配置，见 §6 |

---

## 3. 为什么是“rootless + Lite 镜像”

### 3.1 不采用系统级共享 Docker

系统级 Docker 只装一个 daemon，所有用户通过 `docker` 组访问：

- `docker` 组等价于 root，任何人可挂载任意目录、读取别人数据；和“用户私有目录”冲突；
- 容器内默认是 root，绑定挂载写出的文件属主通常是容器里的 UID（如 1000/999），
  和宿主机登录用户的 UID 可能不一致，用户自己反而改不了；
- Windows 方案是每用户一个进程，Linux 改用共享 daemon 会引入不同的隔离和回收语义。

系统级 Docker 的唯一优势是镜像只存一份、启动简单，但可以通过“每用户按需加载离线镜像”
部分缓解（代价见 §7）。

### 3.2 rootless 每个用户一个 daemon

- daemon 以当前用户身份运行，Docker socket 放在用户私有运行目录；容器里的 root
  映射到宿主机上的这个用户，绑定挂载写出的文件属主就是用户自己；
- 每个用户的数据、端口、密钥、进程回收互不影响，和 Windows 的 `localappdata` 实例
  是同一模型；
- 日常启动、停止不需要 root。

代价（必须写进安装器，而不是留给用户猜）：

- 需要内核支持非特权 user namespace、cgroup v2，并给每个用户分配 `/etc/subuid`、
  `/etc/subgid` 范围；`newuidmap` / `newgidmap` 需要 setuid root。这些属于宿主机前提，
  不能靠随包二进制全部消除，见 §6。
- 每个用户的 daemon 有自己的一份镜像存储，磁盘占用随用户数增长；
- 每个用户都要起一份 Lite + docreader，内存也随用户数增长。

因此：**同一用户只允许一个 WeKnora 实例**；不做“每个用户多目录多实例”。

### 3.3 为什么不用标准版 Compose 镜像

| 维度 | Lite 镜像（推荐） | 标准版 Compose |
|---|---|---|
| 与 Windows 一致 | 同一个二进制构建、同一套 SQLite 迁移和配置 | 数据库、队列、登录/空间模型都不同 |
| 每用户服务 | app + docreader | app + frontend + postgres + redis + docreader |
| 每用户常驻内存 | 低 | PostgreSQL、Redis、前端各占一份 |
| 数据目录 | 一个目录挂到容器 `/data` | 多个卷分别挂载，PostgreSQL 文件属主还会落到子 UID |
| 多空间/组织 | 不支持（和 Windows 一样） | 支持 |
| 离线包 | 可自己构 Lite 镜像 | 使用官方镜像，但包更大 |

如果后续明确需要共享空间、组织、多个检索后端，再在 Linux 上换标准版；那是另一条产品线，
不是这一个安装包的“开关”。两者可以共用本文的打包/用户隔离外壳。

---

## 4. 安装包格式与内容

### 4.1 格式选择

| 格式 | 结论 |
|---|---|
| `.deb` / `.rpm` | 否。只适配 Debian/RPM 系，依赖目标机包源，无法做到“干净系统、一个包多发行版” |
| AppImage | 否。面向桌面 GUI，依赖 FUSE，自身不解决 daemon、镜像、系统用户运行时 |
| 只发 Docker 镜像 tar | 不够。目标机没有 Docker，也没有每用户的启动/开户/选目录逻辑 |
| 纯 `.tar.gz` + `install.sh` | 可以，但单文件分发和校验体验差；可作为 `.run` 的等价展开形态一并产出 |
| **自解压 `.run`** | **采用**。shell 头 + 内嵌压缩 payload；只依赖 `/bin/sh`、可用的解压器（随包带）和内核能力 |

### 4.2 包内容

```
WeKnora-Linux-x86_64-v0.9.1-offline.run
├─ 自解压头（POSIX sh）
│  ├─ 校验完整性（内嵌 SHA256；可选 detached 签名）
│  ├─ 检查架构、内核、user namespace、cgroup
│  └─ 提取 payload 到临时目录后 exec install.sh
└─ payload.tar.zst
   ├─ bin/
   │  ├─ dockerd / docker / containerd / runc / ...   Docker 官方静态构建
   │  ├─ docker-compose                              Compose v2 静态二进制
   │  ├─ rootlesskit / slirp4netns / fuse-overlayfs  rootless extras
   │  └─ weknora                                     每用户控制命令
   ├─ images/
   │  ├─ weknora-lite-<version>.tar.zst              Lite 镜像（含前端、迁移、词典）
   │  ├─ docreader-<version>.tar.zst                 官方 docreader 镜像
   │  └─ manifest.json                               镜像名、tag、digest、CPU 架构
   ├─ compose/
   │  ├─ docker-compose.yml                          仅 app + docreader
   │  └─ env.lite.template                           容器内路径，不写宿主机绝对路径
   ├─ scripts/
   │  ├─ install-system.sh                           一次 root 安装/前提检查/卸载
   │  ├─ lib.sh
   │  ├─ provision.sh                                注册、登录、建 API Key
   │  ├─ model-config.sh                             模型探测与 builtin_models.yaml
   │  ├─ mcp-endpoint.sh                             只读 MCP 端点
   │  └─ backup.sh / move-data.sh / upgrade.sh
   ├─ dsh-plugin/                                    Linux 分支的 DSH 插件
   └─ docs/  LICENSE  VERSION
```

构建机（Linux x86_64/aarch64，联网）负责：固定 Docker/Compose/rootless 版本与 SHA256、
构建 Lite 镜像、`docker save` 出离线镜像、生成清单、压缩并拼接 `.run`。目标机全程不联网。

### 4.3 包大小

主要是 docreader 镜像。预计未压缩 2–4 GB，zstd 后视镜像内容在 1–2 GB 量级；具体以首次构建
为准。若包过大，可把“运行时 + 脚本”（约几百 MB）与“离线镜像”（GB 级）拆成两个 `.run`，
但默认交付仍是一个文件，避免现场漏拿。

---

## 5. 运行模型

### 5.1 一次系统安装（root）

`./WeKnora-Linux-...run --install`（或先解包再 `sudo ./install-system.sh`）：

1. 检查/修复 rootless 前提：非特权 user namespace、cgroup v2、`/etc/subuid` `/etc/subgid`
   为每个用户留出映射范围、提供 setuid 的 `newuidmap/newgidmap`；在需要时写入
   sysctl/AppArmor 配置。**只做一次，不创建共享 daemon**。
2. 把 `bin/`、`images/`、`scripts/`、`compose/` 解压到 `/opt/weknora`（root 只读，镜像
   清单带 digest）。
3. 安装 `/usr/local/bin/weknora`（或 `/opt/weknora/bin/weknora` 的符号链接）。
4. 可选安装用户级 systemd 模板，或把 daemon 启动交给 `weknora` 自己管理。
5. 不改动任何用户的数据目录；卸载时保留用户数据。

这一步需要管理员，和 Windows 安装器需要管理员一致。若单位禁止 rootless，见 §7 的回退。

### 5.2 每个用户首次初始化

由 DSH 插件（首次未初始化时）或用户手工调用：

```
weknora init --data-dir /home/alice/WeKnoraData
```

1. 校验目录：绝对路径、本机可写、非 NFS/CIFS/sshfs、足够空间、权限收紧到 0700；
   目录已存在但非空时只接受带 WeKnora 标记的旧实例（防误选）。
2. 写实例记录到 `~/.config/weknora/instance.json`（数据目录、端口、版本、创建时间）。
3. 生成或沿用密钥：`SYSTEM_AES_KEY`、`JWT_SECRET`、docreader token、本地账号密码等，
   落在数据目录 `secrets/`（0600）。
4. 用 `rootlesskit` 启动当前用户的 `dockerd`：
   - data-root 在 `~/.local/share/weknora/engine`（可重建，不属用户数据）；
   - socket 在 `$XDG_RUNTIME_DIR/weknora/docker.sock`，权限仅本人；
   - 优先用用户级 systemd unit（`systemd --user`），没有 systemd 时用 `setsid` + pid 文件；
   - 只加载本包 `/opt/weknora/images` 里的镜像。
5. 生成 Compose override：把用户目录绑定到容器 `/data`、docreader token 以只读方式挂入；
   Compose 项目名按 UID（如 `weknora-1000`），不写死 `container_name`。
6. `docker compose up -d`，等待 `/health`。
7. 复用现有 `provision` / 模型预置 / MCP 逻辑：注册本地账号、建 API Key，写
   `<数据目录>/credentials.json`；生成 `builtin_models.yaml`；建只读 MCP 端点。
8. 把 API 监听在 `127.0.0.1:<该用户端口>`；从 18080 起找空闲端口，冲突时重新选。

启动失败只写 `<数据目录>/logs/bootstrap.log`，不弹窗；DSH 插件在设置的时间窗口内等待
`/health` 和凭据文件，超时给出日志路径。

### 5.3 目录布局

**用户选择的数据目录**（可整体备份/迁移/删除，权限 0700）：

```
<data-dir>/
├─ weknora.json                 数据目录标记、数据格式版本
├─ data/
│  ├─ db/weknora.db             SQLite（WAL）
│  └─ files/                    上传的文件、图片
├─ config/
│  ├─ env.lite                  app 容器内路径（/data/...），不含宿主机绝对路径
│  └─ builtin_models.yaml       模型预置
├─ secrets/                     AES / JWT / docreader token / 本地账号
├─ logs/                        bootstrap、server、docker 相关日志
├─ backups/                     备份
└─ credentials.json             DSH 用的 API Key + 端口
```

**程序与可重建状态**（不属于用户数据）：

```
/opt/weknora/                   只读程序、静态工具、离线镜像
~/.config/weknora/instance.json 指向用户选的数据目录
~/.local/share/weknora/engine/  当前用户 rootless dockerd 的 data-root
$XDG_RUNTIME_DIR/weknora/       socket、pid、锁；重启后消失
```

Windows 上程序在 `C:\Program Files\WeKnora Lite`、用户数据在 `%LOCALAPPDATA%\WeKnora Lite`；
Linux 上对应 `/opt/weknora` 与用户选目录。镜像和 daemon 缓存可随时从安装包重建，所以不
写进数据目录；如果现场要求“连镜像缓存也必须在我选的目录里”，用
`weknora init --engine-in-data-dir` 把 engine 目录挪到 `<data-dir>/.engine` 即可，代价是
备份/移动时会带上几 GB 的镜像。

`env.lite` 使用容器内路径（`/data/data/weknora.db`、`/data/data/files`、`/data/config/...`），
因此数据目录整体搬到另一个绝对路径后无需改配置，重启容器即可。SQLite 文件本身与 Windows
版相同（同为 Lite 引擎、同版本迁移），可在版本一致时搬数据目录过去，但需按目标系统重新生成
`env.lite` 和凭据路径。

### 5.4 进程与 DSH 集成

- DSH 插件激活时调用 `weknora start --quiet`；退出/卸载时调用 `weknora stop`（`docker compose
  down`，保留数据与镜像）。首次使用前没有实例记录时，插件要求用户选目录。
- DSH 插件不再假定 `%LOCALAPPDATA%` 和 PowerShell：按平台选择适配器，Windows 保持现有
  PowerShell 脚本，Linux 调用 `/usr/local/bin/weknora` 并读取 `~/.config/weknora/instance.json`
  和 `<data-dir>/credentials.json`。
- 目录选择：DSH 页面选目录或直接输入绝对路径；CLI 也接受 `--data-dir`。不依赖
  `zenity/kdialog` 这类目标机可能没有的工具。
- 默认只监听 loopback；DSH 只通过本机 HTTP 调 WeKnora。不提供对内网的入口，和 Windows
  “DSH 是唯一界面”的定位一致。
- 维护：`weknora status`、`weknora logs`、`weknora backup [--out]`、`weknora stop`、
  `weknora upgrade <新安装包>`、`weknora destroy --yes`（只删实例记录，不删用户数据）。

### 5.5 docreader

- 使用官方 `weknora-docreader` 镜像，作为同一 Compose 项目的内部服务，不发布宿主端口；
  与 Lite 容器在同一私有网络，用 gRPC + token。
- token 放在数据目录 `secrets/`，只读挂载；docreader 本身不持久化用户数据（临时目录为
  tmpfs）。因此“所有用户数据在所选目录”仍成立。
- docreader 常驻开销大，可后续增加“解析时启动、空闲回收”的开关；首版先常驻，保证 PDF
  上传立即可用。

---

## 6. 跨发行版与“同一个包”的边界

容器镜像内的用户空间与宿主发行版无关，Docker 静态二进制也不依赖目标机的 glibc/musl；
真正无法随包携带的是**宿主机内核能力**和**需要特权身份建立的 UID 映射**。

| 项 | 是否随包 | 说明 |
|---|---|---|
| WeKnora Lite / docreader 用户态 | 是 | 镜像自带 |
| Docker Engine、Compose、rootlesskit、slirp4netns、fuse-overlayfs | 是 | 官方静态构建 |
| 非特权 user namespace | 否 | 内核提供；被发行版配置禁用时需要 root 开启 |
| cgroup v2 / 资源限制 | 否 | 内核/启动参数提供 |
| `/etc/subuid`、`/etc/subgid`、`newuidmap/newgidmap` | 部分 | 范围需要管理员配置；setuid helper 可用发行版包或随包静态 helper（需安全评审） |
| SELinux/AppArmor 策略 | 否 | 管理员配置/放行 |
| 32/64 位与 CPU 架构 | 否 | 每个架构单独出包 |

建议的支持基线（首次实测后写死到 preflight 与文档）：

- x86_64 或 aarch64，内核 **≥ 5.10**（推荐 5.15+），cgroup v2，启用非特权 user namespace，
  文件系统支持 overlay 或 FUSE；
- 主流 systemd 发行版：Ubuntu 22.04+、Debian 12+、Rocky/Alma/RHEL 9+、
  openEuler 22.03+ 等。无 systemd 环境用直接启动兜底（资源限制能力降级）。
- CentOS 7（内核 3.10）、未开启 user namespace 或 cgroup v1 的环境不承诺支持；需要时走
  §7 的系统级 Docker 回退。

所以答案是：**同一个 `.run` 可以在上述支持矩阵内的不同发行版上使用；不是“任何 Linux 都
能用”。** 包内 preflight 必须在安装/首次启动时明确列出缺哪项、需要管理员执行哪条命令，
而不是解压后运行到一半才失败。若要让“老内核/政府版系统”也统一覆盖，必须增加系统级
rootful Docker 分支；那是同一个外壳下的第二运行模式，隔离性和属主体验会下降。

---

## 7. 备选与回退

### 7.1 系统级 Docker + 每用户 Compose 项目

保留本方案的程序包、镜像、Lite 镜像和每用户数据绑定，只把“每用户 rootless daemon”换成
“一次 rootful daemon + 每用户项目名/端口”。优点是内核前提少、镜像共享、旧系统也能跑；
缺点是用户需在 `docker` 组（等价 root）、数据文件属主需要额外处理、用户间隔离变弱。
只在“管理员明确允许、机器为单人或可信多人”时启用，且不得把它描述成私有隔离。

### 7.2 标准版 Compose

如果需求变为共享空间/组织/多种解析后端，用官方标准版镜像替换 Lite；用户外壳、离线打包、
选择目录、rootless/系统级模式仍然适用，但要处理 PostgreSQL/Redis 的多卷与属主，数据也
不再是同一个 SQLite 文件。与 Windows 不再共享数据格式。

---

## 8. 实施顺序与验收

1. **先验证最小闭环**（Ubuntu 22.04/24.04 实机/VM）：构建 Lite 镜像 → rootless dockerd →
   Compose（app + docreader）→ 选一个数据目录 → `/health`、注册、API Key、上传 PDF →
   重启后数据仍在 → 两个系统用户互相看不到数据。
2. 把 Windows 的 `provision.ps1`、`model-config.ps1`、`mcp-endpoint.ps1`、备份/重置逻辑
   移植为 POSIX sh；把 DSH 插件拆成 Windows/Linux 两个平台适配器，工具定义不变。
3. 实现 `install-system.sh`、`weknora`、`.run` 构建脚本（固定版本与 SHA256、离线镜像清单）。
4. 在 Debian 12、Ubuntu 24.04、Rocky 9 各做一次离线安装/启动；在缺少 userns/cgroup 的
   环境验证 preflight 报错与 root 修复步骤；验证无 systemd 的兜底启动。
5. 验收至少覆盖：离线装机、每用户选目录、首次自动开户、Windows 同款工具调用、PDF 解析、
   停止/重启、移动数据目录、备份/恢复、卸载保留数据、同一用户启动第二实例被拒绝。

---

## 9. 需要先拍板/实测的点

1. **是否接受 rootless 的内核前提**：目标机器是否有 Ubuntu 22.04+/RHEL 9+ 级别内核；
   是否允许一次 root 配置 user namespace 和子 UID。若目标包含大量老系统，需要把
   “系统级 Docker 分支”纳入首版。
2. **`newuidmap/newgidmap` 的来源**：用发行版包（干净系统上可能没有本地包源）还是随包
   提供静态 setuid helper（需要安全评审与签名策略）。
3. **每用户镜像复制**的磁盘预算与是否接受；是否把 engine 缓存放进数据目录。
4. **docreader 常驻内存**（每用户约一份）与是否做按需启动。
5. **DSH 插件 Linux 分支**的目录选择交互由谁提供（DSH 页面控件还是文本输入）。
6. Linux 与 Windows 是否需要直接搬数据目录；若需要，固定同一 Lite 版本并做一次跨平台
   打开/迁移实测。
