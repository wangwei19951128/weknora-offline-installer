# Linux 标准版共享部署方案（root 安装，多系统用户共用一套 WeKnora）

> 状态：**设计稿，尚未实现、未实跑**。目标系统：银河麒麟 V10、openEuler 24.03 LTS、
> 统信 UOS 等国产 Linux；核心版本 WeKnora v0.9.1。
>
> 适用场景：一台机器由 root 安装一次，多个 Linux 系统用户共同使用；需要 WeKnora
> 自带的空间成员、组织/共享空间、知识库共享等能力；DSH 仍是主要调用方。

> **最终建议：采用“单套标准版共享实例 + rootful 专用 Docker + 管理员统一数据根”**。
> 为换取原生共享能力，放弃“每个 Linux 用户各自选择一份 WeKnora 服务数据目录”；普通系统
> 用户的数据隔离由 root-only 服务数据根 + WeKnora 账号/空间权限实现。每用户仍可有自己的
> 本地私有工作目录（源文件/导入导出），但它不是 WeKnora 的服务端存储。

---

## 1. 结论

**装一套共享的 WeKnora 标准版，系统级 Docker（rootful）跑一次，所有系统用户通过
WeKnora 账号使用；不再做“每个系统用户一个 Docker 实例”。**

这与上一版 [Linux-Docker方案设计.md](Linux-Docker方案设计.md) 的差别是根本性的：

| 维度 | 旧方案（无共享） | 本方案（需要共享） |
|---|---|---|
| 引擎 | WeKnora Lite（SQLite） | WeKnora 标准版（PostgreSQL + Redis + docreader + app/frontend） |
| 实例数 | 每个系统用户一份 | 全机一份共享实例 |
| Docker | 每用户一个 rootless daemon | 一个 rootful 系统 daemon，由 root 管理 |
| 安装 | root 装程序 + 前提，用户自己起 daemon | root 装程序、镜像、daemon、服务并启动 |
| 数据目录 | 每个用户选自己的目录 | **root/管理员选一个共享数据根目录** |
| 用户概念 | Linux UID = 实例边界 | Linux UID 只决定登录系统；WeKnora 账号/空间才是共享边界 |
| 共享能力 | 无 | 空间成员、组织（共享空间）、知识库/智能体共享 |
| 镜像/程序 | 每用户各自 rootless 镜像库 | 镜像只存一份，所有系统用户共用 |

**共享功能与“每用户一份数据目录”在 WeKnora 原生模型里冲突**：标准版的数据库、Redis、
文件存储是全局共享的，共享发生在同一套数据库里的空间（Tenant）和组织（Organization）
之间，不是不同进程/不同数据目录之间。要共享知识库，就必须共用一套服务和数据根目录；
个体私有性由 WeKnora 的空间隔离与权限控制实现，而不是 Linux 文件系统隔离。

如果同时还要“某个用户自己的完全私有目录”，只能额外再跑一份完全独立的标准版/Lite 实例，
它不参与共享。不建议在同一台共享机上默认这样做，因为资源占用和运维成本会翻倍。

---

## 2. 谁能用程序/镜像，谁能用数据

### 2.1 root 安装后的共享

root 安装的是一套**系统级**资源：

```
/opt/weknora/                    程序、脚本、离线镜像 tar、管理工具（root 所有，全局可读）
/var/lib/weknora/engine/         WeKnora 专用 Docker daemon 的 data-root（镜像只在这里存一份）
/etc/weknora/                    实例配置、端口、版本、systemd unit
/run/weknora/docker.sock         专用 daemon 的 socket（仅 root 可访问）
<管理员选择的数据根>/
  pgdata/                        PostgreSQL（ParadeDB）数据
  redis/                         Redis AOF
  files/                         上传文件
  config/                        env、模型配置
  secrets/                       AES/JWT/DB/Redis/gRPC token
  docreader-auth/                docreader token
  logs/  backups/                日志与备份
```

- 所有系统用户共享 `/var/lib/weknora/engine` 里的镜像、`/opt/weknora` 里的程序；
  **不需要每个用户重新加载镜像**。
- 普通用户**不需要、也不应该**加入 `docker` 组。他们通过 HTTP 访问 WeKnora（DSH 插件
  或浏览器）；Docker 由 root 的 systemd 服务管理。
- `/run/weknora/docker.sock` 只给 root，避免普通用户绕过 WeKnora 权限直接操作容器和数据。
- 共享实例的数据目录必须由 root/管理员选择（如 `/srv/weknora`）；普通用户没有文件系统
  访问权限，只能通过 WeKnora 的空间权限读写数据。备份/升级也由 root 执行。

这与上一版 rootless 的差别：rootless 每个用户的 daemon 有独立镜像库，镜像不能直接共享，
每个用户要往自己的库加载一份，磁盘随用户数增长。**只要需要共享，rootful 共享 daemon
才是正确形态。**

### 2.2 一个用户的私有性现在由什么保证

- 每个 Linux 用户对应一个 WeKnora 账号（或由管理员创建/邀请）；
- 个人空间里的知识库默认只有该账号/空间可见；
- 共享通过 WeKnora 的邀请成员、组织（共享空间）、知识库/智能体共享完成；
- Linux 文件系统层面这些数据都在同一个管理员目录里，root 始终可见——这是“共享部署”的
  必然结果，不是安装包的缺陷。

### 2.3 系统用户、WeKnora 用户和“只能看到自己的数据文件”

这是两层不同的身份，不能互相替代：

| 层 | 身份 | 决定什么 |
|---|---|---|
| 操作系统 | Linux UID/GID | 谁能登录、读写哪些本地文件、启动哪些进程 |
| WeKnora | User / Tenant（空间） / API Key | 谁能登录 WeKnora、访问哪些知识库、能否共享 |

**使用原生共享功能必须有 WeKnora 用户。** 共享的授权对象是 WeKnora 账号/空间，不是
Linux UID；没有应用层账号就无法区分“谁共享给谁”。但“需要用户”不等于“必须手工创建”：

- 开放注册时，DSH 插件可在 Linux 用户首次使用时用其身份自动注册并开户；
- 关闭注册/仅邀请时，由管理员按 Linux 用户名预建账号并邀请；
- 有 OIDC/企业 IdP 时，可做单点登录，由 IdP 的用户名/邮箱映射到 WeKnora 账号；WeKnora
  仍会保存一条应用用户记录。

Linux 用户和 WeKnora 用户的绑定关系，最终落在**该 Linux 用户 home 下的私有凭据文件**
（或 SSO 会话）上：文件权限 0600，只有该 UID 和 root 能读；DSH 以该用户身份运行，读到的
就是该用户自己的 WeKnora 身份。不要把一个 full-access Key 写进共享目录给所有系统用户
共用，否则 WeKnora 的身份层就失效了。

对于“不同用户登录操作系统后，只能看到自己的数据文件，不能看到其他人的”，需要分清楚
想要的隔离层级：

1. **操作系统文件可见性（推荐、可实现）**
   - 共享实例的数据根由 root 持有，目录权限 0700（如 `/srv/weknora`），普通系统用户
     没有任何访问权限；他们只能通过 WeKnora 的账号权限经 HTTP 访问。
   - 每个用户自己的凭据、待上传文件、下载/导出文件放在自己的 0700 home 目录。
   - 这样用户用文件管理器只能看到自己的文件，看不到任何其他系统用户的 WeKnora 底层
     数据，也看不到共享实例里的其他人数据。被共享的知识库只有通过 WeKnora 页面/DSH
     按授权可见，这是显式共享，不是文件系统泄露。
2. **WeKnora 应用层**
   - 每个 Linux 用户用自己的 WeKnora 账号；默认只有个人空间可见；
   - 共享由空间成员/组织/知识库共享记录明确授予。应用层不会因为两个 Linux 用户在同一台
     机器上就自动互见。
3. **物理上按系统用户拆分 WeKnora 的全部数据（与原生共享不能同时满足）**
   - 一套标准版的 PostgreSQL/Redis 是共享的，知识库、分块、向量、会话、审计等都在
     同一个数据库实例里；原生共享需要这个共同实例。
   - 如果要求“每个 Linux 用户一个目录，目录里是该用户完整的一套 WeKnora 数据，同时
     两个目录之间还能用官方共享功能互享”，标准版做不到。两条路只能选一条：
     - 一套共享实例（推荐）：数据在 root-only 共享根，靠 WeKnora 权限隔离；
     - 每用户一套独立实例（Lite 或标准版）：数据目录物理隔离，但没有跨实例的原生共享。
   - 中间方案：共享实例的**上传文件**可以按空间配置各自的存储目录（标准版支持按空间/
     知识库选择存储后端，本地存储路径包含空间 ID），把某个用户的文件落到其私有目录，
     共享时由应用代为读取。但数据库/索引仍共享，且该目录对应用容器必须是可写的，
     需要额外的属主/ACL 设计，不能当作普通 Linux 文件隔离来承诺；应作为二期验证项。

无论哪种，**root/管理员始终能读共享实例的全部数据**，容器内服务进程也能读；Linux 文件
权限只能防普通用户彼此查看，防不了 root 或拥有 Docker/数据库权限的人。若这一条也不接受，
只能拆机器/虚拟机或引入应用层加密，这已经超出一个安装包的范围。

---

## 3. 安装包格式

仍然建议**按 CPU 架构区分的自解压离线 `.run`**：

```text
WeKnora-Linux-x86_64-v0.9.1-offline.run
  ├─ POSIX sh 自解压头（完整性校验、架构/内核/能力 preflight）
  └─ payload.tar.zst
     ├─ bin/           Docker 静态引擎、Docker Compose（rootless 组件不再必需）
     ├─ images/        weknora-app / weknora-ui / docreader / postgres / redis
     ├─ compose/       精简后的标准版 compose（仅必需服务）
     ├─ scripts/       install-system.sh / instance init / backup / upgrade / admin
     └─ dsh-plugin/    Linux + 标准版多空间适配
```

内容与上一版不同：

- 引擎镜像从“Lite + docreader”换成标准版的 app、frontend、docreader、PostgreSQL
  （ParadeDB 镜像）、Redis；默认不带 qdrant/milvus/langfuse 等可选 profile。
- Docker 引擎只作为 rootful 系统 daemon 使用；rootlesskit/slirp4netns/fuse-overlayfs 不再
  是必需依赖（保留只会增加兼容面和体积）。
- 镜像仍按官方的 digest 固定；`docker save` 时使用多架构镜像中目标架构的版本。
- 根安装器负责：检查内核/cgroup/overlay/iptables/安全模块、安装静态 daemon 与镜像、
  生成 systemd 服务、启动并等待健康；用户数据目录在安装时由 root 指定或从交互中选择。

安装包体积会比 Lite 方案大（标准版有 PostgreSQL/Redis/前端/完整 docreader），预计未压缩
数 GB，zstd 压缩后仍是 GB 级；具体以首次构建为准。

---

## 4. 运行与用户流程

### 4.1 root 安装和启动

1. root 运行 `./WeKnora-Linux-...run --data-dir /srv/weknora`。
2. preflight：架构、内核、cgroup v1/v2、overlay、iptables/nftables、systemd、
   SELinux/KYSEC/AppArmor；缺项明确报错或由 root 修复。
3. 解压程序与镜像到 `/opt/weknora`，在 `/var/lib/weknora/engine` 初始化专用 daemon。
4. 生成数据根下的初始密码、AES/JWT/DB/Redis/gRPC token 等（首次安装后固定）。
5. 启动 `weknora-docker.service`（独立 socket `/run/weknora/docker.sock`）和
   `weknora.service`（Compose 项目），只监听 `127.0.0.1` 的 API/前端端口。
6. 初始化系统管理员账号（`WEKNORA_BOOTSTRAP_SYSTEM_ADMIN_EMAIL` 或安装器生成的管理员
   凭据）；管理员用浏览器在管理页建空间、组织并邀请成员。
7. 服务开机自启；DSH 插件不再负责拉起服务，只负责连接和调用。

专用 daemon 的好处：不和目标机以后可能安装的系统 Docker 共用 socket、镜像库和防火墙
规则；卸载时只停自己的服务。它仍以 root 运行，所以必须限制 socket 权限。

### 4.2 普通系统用户

- 首次在 DSH 中使用时，插件在本机服务上为该用户开户（开放注册时）或要求管理员先邀请；
  凭据落在**该 Linux 用户自己的 home**（如 `~/.config/weknora/credentials.json`，0600），
  不放进共享数据目录，避免用户之间互相读 API Key。
- 用户能使用的知识库取决于其 WeKnora 账号所在的团队空间/组织共享关系；系统 UID 本身
  不参与授权。
- 普通用户不需要启动/停止 Docker，不需要 root；如服务未运行，由管理员/systemd 恢复。

### 4.3 DSH 插件必须改的两件事

切换标准版不是“换镜像”这么简单。当前 Windows 版插件假设 WeKnora Lite 是单空间，
并且会为每个 OS 用户自动建一个 full-access API Key。标准版里：

1. **多空间**：一个账号可以属于多个空间，知识库/模型/会话都归属空间。插件需要能选择/
   切换“当前空间”，否则只会看到一个默认空间。
2. **权限模型不同**：空间 API Key 是绑定空间的机器主体，不等于用户身份；创建/管理 API
   Key 需要空间的 Owner 角色。普通成员不能再像 Lite 那样自行创建 full-access Key。
3. **共享知识库**：组织共享的知识库需要按“当前空间可访问的共享知识库”来处理；插件里的
   `knowledge_search`/上传/建库等工具需要明确操作的是哪个空间、哪个共享库，是否具备写权限
   （共享通常只授予读取/检索，写操作仍归来源空间）。

建议先拍板一种共享模型：

- **团队空间**（推荐先做）：管理员建一个团队空间，把所有用户作为成员加入。普通成员用
  自己的账号登录；DSH 插件用用户登录态（JWT）而不是“每用户一个 full-access API Key”，
  这样角色权限才是用户本人的。若坚持用 API Key，只能由 Owner 按用户创建受限 Key
  （限定能力 + 知识库白名单），这会变成管理员维护的机器凭据。
- **个人空间 + 组织共享**：每个用户有自己的个人空间（是 Owner，可建自己的 Key），再通过
  组织把知识库共享给其他空间。所有权/写权限留在来源空间，接收方按共享权限读。插件需要
  增加“列出/使用共享知识库”的能力；Windows 现有实现不覆盖这些。

无论哪种，**共享管理（建组织、共享知识库、邀请成员）仍建议走官方 Web 页面**，DSH 工具
先保持知识检索/上传/管理能力，不要试图把所有共享管理都塞进 DSH。这也意味着标准版安装
包必须带 frontend（官方 UI），并把前端端口提供给用户。

---

## 5. 麒麟 V10、openEuler 24.03、统信 UOS 能否共用一个包

**用 rootful 模式后，同一个 x86_64 `.run` 有较大可能覆盖这三种系统；但必须按发行版和
版本建立支持矩阵，不能承诺“任意版本都能装”。** 关键差异不在应用镜像，而在宿主内核和
安全策略。

### 5.1 已知差异

| 系统 | 内核/cgroup 现实 | 对安装包的影响 |
|---|---|---|
| 银河麒麟 V10（含 SP1/SP2/SP3 等） | 多个 V10 版本的服务器版内核为 4.19 LTS，使用 cgroup v1；4.19 的 cgroup v2 缺少 cpuset，不能按常规 cgroup v2 支持对待 | **不能用 rootless Docker 的 cgroup v2 假设**；rootful daemon 用 cgroupfs/systemd 驱动，需针对 4.19 验证 |
| openEuler 24.03 LTS | 内核 6.6、cgroup v2、systemd 环境 | rootful 较常规；仍需检查 ARM64 镜像和安全策略 |
| 统信 UOS（服务器/桌面，不同版本） | 版本间内核不同（常见 4.19，也有 5.10 等） | 按实际 `uname -r`/安全模块验证；不能只按“UOS”一个名字判断 |

### 5.2 实际必须先验证的宿主依赖

这些依赖随包带不全（内核模块/策略不能靠用户态 tar 包替代）：

1. **cgroup v1 与 Docker 版本**：Docker Engine 29 已弃用 cgroup v1，但该版本线在
   2029-05 前仍保留 cgroup v1 支持；不要使用可能移除 v1 的未来版本。安装包必须固定并
   实测某个同时支持 cgroup v1/v2 的 Engine 版本（例如 29.x 或更保守的已验证版本），
   并禁止目标机自动升级 Docker。
2. **容器网络**：Docker bridge/NAT 需要 `iptables` 或 `nftables` 用户态工具及对应内核模块
   （`br_netfilter`、NAT/overlay 等）。麒麟/UOS 的旧内核通常走 iptables legacy，openEuler
   24.03 更多走 nftables。安装包要检测、选择并验证，缺项应在装前暴露，而不是启动后
   容器网络不通。
3. **overlay/文件系统**：检查 overlay2 是否可用；数据根不要放 NFS/CIFS 等网络文件系统。
4. **安全模块**：麒麟 KYSEC、开欧拉/麒麟的 SELinux、统信的 AppArmor/安全中心等可能限制
   未签名二进制、模块加载、容器挂载和端口。可能需要将 WeKnora 的二进制/镜像/数据目录
   加入白名单、关闭对应强制模式或由厂商签发策略。这不是安装包能凭“静态二进制”绕过的，
   必须在每种目标系统上实测，并写入部署前置条件。
5. **systemd/服务**：三者都以 systemd 为主，使用独立 unit 和专用 socket；不能用目标机
   已有的 `docker.sock` 假设。
6. **CPU 架构**：麒麟 V10/UOS/openEuler 常在鲲鹏、飞腾等 ARM64 机器上部署。
   `linux/amd64` 的包不能运行。必须分别产出 x86_64 与 aarch64 包，并确认
   ParadeDB/PostgreSQL、docreader、app、frontend、Redis 每个镜像都有目标架构版本；
   缺 arm64 的组件要自行构建，否则无法覆盖 ARM 机器。

### 5.3 结论表述

- **同一个包（同架构、同一支持矩阵）**：可以覆盖麒麟 V10、openEuler 24.03、UOS 的
  经过验证的版本；安装器做运行时检测和适配（cgroup v1/v2、iptables/nft、systemd）。
- **一个包覆盖所有版本/所有架构**：做不到。内核模块、安全策略、ARM64 镜像需要分别
  验证；不同版本 UOS/麒麟可能内核和默认安全配置不同。
- 首版建议把目标机器限定为“一个已验证内核版本 + 一个架构”，先在 x86_64 的
  麒麟 V10 / openEuler 24.03 / UOS 各跑一遍完整安装（离线、重启、备份、共享空间、
  PDF 解析），再扩大矩阵。

---

## 6. 推荐的首版范围

1. **模式**：只做 rootful 共享标准版；默认安装一套，服务开机自启，只用专用 daemon。
2. **数据**：root 指定一个共享数据根目录；所有数据库、文件、配置、密钥、日志、备份都在
   其中；用户私有性靠 WeKnora 空间权限。
3. **用户**：WeKnora 本地账号；管理员建团队空间/组织并邀请成员；每用户在 DSH 中用自己
   的账号，不用共享 full-access Key。
4. **共享**：先把“一个团队空间 + 成员角色”跑通，再补“组织 + 跨空间知识库共享”在 DSH
   中的可见性。
5. **平台**：x86_64 包先覆盖 openEuler 24.03 和麒麟 V10 一个具体版本/UOS 一个具体版本；
   ARM64 另打包，并先核实全部镜像的 arm64 可用性。
6. **前端**：标准版必须带官方 Web UI（共享管理、组织、成员、邀请都在这里）；前端只监听
   `127.0.0.1` 或按部署需要单独开放。

---

## 7. 与原方案的关系

- 原 [Linux-Docker方案设计.md](Linux-Docker方案设计.md) 的 rootless 每用户模型适用于
  “不需要共享、强调 Linux 文件系统隔离”的场景；在麒麟 V10/UOS 的 4.19/cgroup v1 上
  本来也不适合作为主方案。
- 本方案优先满足共享能力，代价是放弃“每用户各自选目录/各自 Docker”的物理隔离。
- 如果最终既要共享又要个人独立实例，建议先确认是否真的不能统一到一个团队空间；否则
  维护两套形态的成本很高。

---

## 8. 待拍板

1. 共享模型选“团队空间”还是“个人空间 + 组织共享”？这决定 DSH 插件用 JWT 登录态还是
   管理员颁发的 API Key。
2. 数据根目录是否固定为 root 安装时选定的一个目录（必须如此才能共享）；普通用户是否
   接受“通过 WeKnora 权限隔离而非 Linux 目录隔离”。
3. 目标机器清单：具体麒麟 V10 版本、UOS 版本、内核版本、是否 ARM64、是否开启
   KYSEC/SELinux/AppArmor。
4. 目标机器是否允许安装一个 rootful 专用 Docker daemon，以及是否已有系统 Docker 要共存。
5. 首版是否需要 ARM64；若需要，先验证各官方镜像的 arm64 可用性。
