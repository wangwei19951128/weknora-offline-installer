# WeKnora Linux 共享版离线安装包（openEuler 24.03 / 麒麟 V10 x86_64/ARM64 试用）

本包是一套 **rootful 专用 Docker + WeKnora 标准版共享实例**：

- 一台机器只安装一份，所有系统用户通过 WeKnora 账号使用；
- 支持官方 Web UI、空间成员、组织/共享空间、知识库共享；
- 所有服务端数据（PostgreSQL、Redis、上传文件、配置、密钥、备份）都在管理员
  指定的数据根目录；普通系统用户无法直接访问该目录；
- 程序、Docker 镜像只安装和保存一份，普通用户不需要 root 或 `docker` 组；
- 目标机不需要预装 Docker、Python、Node 或联网；除内核模块和系统基础工具外，
  运行依赖随包带入。

> 本版是试用包。WeKnora 标准版 compose 栈、健康检查和开户脚本已在
> Docker Desktop 的 Linux 容器环境上验证；**完整的 root 安装流程仍需在 openEuler
> 24.03 或麒麟 V10 目标机上实测**。提供 x86_64 与 aarch64 包；麒麟 V10 提供
> x86_64 与 ARM64 试用包。麒麟 V10 SP1 ARM64 现场已暴露 KYSEC 执行控制拦截
> systemd 脚本的问题，当前安装器已加入 KYSEC 识别和自有文件信任处理，待目标机
> 复验；统信 UOS 尚未纳入本包。

## 1. 前置条件

- openEuler 24.03 LTS x86_64/aarch64，或银河麒麟 V10 x86_64/ARM64（内核版本随
  SP 不同，现场 SP1 aarch64 为 5.4.18；cgroup v1 或 v2，systemd 正常）试用；
- root 权限；
- 至少约 20–30 GB 可用磁盘（包本体 + 解压临时目录 + 镜像库 + 数据）；
- 主机有 `iptables`（openEuler 通常是 `iptables-nft`；麒麟 V10 通常是
  iptables legacy）和 `curl`；
- 内核模块可加载：`overlay`、`nf_tables`、`ip_tables` 等；安装器会尝试
  `modprobe`，并写入 `/etc/modules-load.d/weknora.conf` 与
  `/etc/sysctl.d/99-weknora.conf`；
- 首次启动会使用 Docker 的默认 bridge（`docker0`，地址 172.30.0.0/16）和 Compose
  网络（172.31.0.0/16）；如果 firewalld 策略很严格，需要放行容器网络或给这些
  网桥/网络加信任。
- 安装器会检测 cgroup 版本：cgroup v2 使用 `systemd` cgroup 驱动，麒麟 V10
  常见的 cgroup v1 使用 `cgroupfs` 驱动；日志中会打印检测结果。

### 银河麒麟 V10 x86_64/ARM64 试用说明

- x86_64 使用 `WeKnora-Linux-x86_64-KylinV10-v0.9.1-offline.run`，ARM64 使用
  `WeKnora-Linux-aarch64-KylinV10-v0.9.1-offline.run`；两包都是麒麟 V10 的
  试用目标，尚未完成整套实机验证；
- 麒麟 V10 使用 cgroup v1 时，安装器自动选择 `cgroupfs` Docker 驱动，不需要
  手工修改 daemon.json；安装日志会显示 `cgroup_driver=...`；
- 安装包固定使用 Docker Engine 29.7.2，不随系统升级。Docker 29 在 2029-05 前
  仍保留 cgroup v1 支持；
- 麒麟 V10 包额外将 Docker 自带的 runc 1.4.3 替换为 runc 1.3.5：runc 1.3.6+
  在旧内核上用带 `nr_blocks/nr_inodes` 的 tmpfs 屏蔽 `/proc/acpi` 等路径，会被
  5.4 内核以 `EINVAL` 拒绝；openEuler 包继续使用 Docker 自带 runc；
- 麒麟 V10 的 KYSEC 执行控制开启时，SP1 的 `getstatus` 可能显示
  `KySec status: enabled` / `exec control : enforcing`；安装器会识别该格式并
  给 `/opt/weknora` 以及 `/var/lib/weknora/engine` 下的自有文件打执行可信标记
  （优先 `kysec_set`，否则用 `setfattr security.kysec.exec=allowed`），不会关闭
  KYSEC 总开关。即使 KYSEC 当前处于软模式或关闭状态，只要检测到 KYSEC 工具
  （或麒麟系统上有 `setfattr`），安装器也会预先打标，避免之后重新开启时服务被拦。
  若站点策略不允许或打标失败，安装器会警告，需要按单位策略手工放行或调整 KYSEC；
- 如果直接执行 `./WeKnora-...run` 报 `/bin/sh: 解释器错误: 权限不够` 或
  `Permission denied`，是 KYSEC 拦截了包脚本本身。可临时用
  `sudo /bin/bash ./WeKnora-...run` 启动（安装器内部也会用 `/bin/bash` 启动
  `install.sh`），或按单位安全策略把包文件加入执行白名单；
- systemd 服务通过 `/bin/bash` 启动 WeKnora 脚本，避免 KYSEC 直接拒绝脚本文件
  执行时连准备步骤都无法开始；
- 如果看到 `weknora-docker.service: Failed at step EXEC spawning ... Permission denied`，
  而文件权限已经是 `-rwxr-xr-x root root`，先运行 `getstatus`；这通常是 KYSEC
  执行控制拦截，不是 chmod 问题。重新运行本包，或按上面的方式给自有文件加执行
  白名单；必要时按单位策略临时关闭 exectl 后再试；
- 如果容器启动时报 `can't mask dir "/proc/acpi" ... invalid argument`，这是旧内核
  与 runc 1.3.6+ 的兼容问题；请使用已固定 runc 1.3.5 的麒麟 V10 包；
- 如果安装日志出现 `WARNING: low free space`，安装器仍会继续，但低于 30 GB 时
  后续镜像加载、知识库导入和备份可能因空间不足失败；应先扩容或释放磁盘再投入数据；
- KYSEC 也可能按站点策略限制容器进程；若主机文件白名单后容器仍被拦截，需要由
  安全管理员配置 KYSEC 对容器/Docker 运行时的放行策略；
- SELinux 为 `Enforcing` 时，容器绑定挂载可能被拒绝；安装器会给出警告，需要
  按目标机策略处理；
- 安装日志会打印 `pagesize`。如目标是 64K 页 ARM64 内核，需要实机验证全部
  镜像和运行时；x86_64 与 openEuler aarch64 包不依赖麒麟安全模块。

## 2. 安装

把对应架构的安装包拷到目标机后（openEuler x86_64 为
`WeKnora-Linux-x86_64-v0.9.1-offline.run`，openEuler aarch64 为
`WeKnora-Linux-aarch64-v0.9.1-offline.run`，麒麟 V10 x86_64 为
`WeKnora-Linux-x86_64-KylinV10-v0.9.1-offline.run`，麒麟 V10 ARM64 为
`WeKnora-Linux-aarch64-KylinV10-v0.9.1-offline.run`）：

```bash
chmod +x WeKnora-Linux-x86_64-v0.9.1-offline.run
sudo ./WeKnora-Linux-x86_64-v0.9.1-offline.run
```

默认数据根为 `/srv/weknora`，只监听 `127.0.0.1`。常用选项：

```bash
# 指定数据根
sudo ./WeKnora-Linux-x86_64-v0.9.1-offline.run --data-dir /srv/weknora

# 让内网其他机器访问 Web UI（同时暴露 API；无 TLS，仅限可信内网）
sudo ./WeKnora-Linux-x86_64-v0.9.1-offline.run --bind-address 0.0.0.0 \
  --public-url http://<服务器IP>:18081

# 指定端口
sudo ./WeKnora-Linux-x86_64-v0.9.1-offline.run --http-port 18080 --ui-port 18081
```

安装器是幂等的：重跑同版本/新版本包会替换程序和镜像，保留数据目录、密钥和端口。
数据目录必须为空（已有 `WeKnora` 实例除外）；请勿选择网络文件系统。

安装完成后终端会打印 UI/API 地址和管理员凭据文件位置：

```bash
sudo cat /srv/weknora/secrets/admin-login.txt
```

管理员账号是安装时自动注册的 `admin@weknora.local`，密码随机生成，仅 root 可读。
忘记密码需要进入数据库/通过管理接口重置（首版未提供自动重置脚本）。

## 3. 首次使用

1. 浏览器打开 `http://<服务器IP或127.0.0.1>:18081`，用管理员邮箱和密码登录；
2. 在“设置 → 模型”里配置对话模型、向量模型（Embedding）等。WeKnora 建知识库
   依赖向量模型；模型服务可以在本机或内网；
3. 创建一个**团队空间**，把所有系统用户作为成员加入；或者让用户各自注册个人空间，
   再建“组织（共享空间）”，把知识库共享到组织；
4. 共享知识库、邀请成员、建组织都在标准版 Web UI 里做。普通用户用自己的账号
   登录，见到的只有自己空间和被明确共享给其空间的内容。

如果模型服务在内网 IP 上，默认 SSRF 防护可能拦截；编辑：

```bash
sudo vi /srv/weknora/config/weknora.env
# 在 SSRF_WHITELIST_EXTRA 中加入模型主机名或 IP
sudo systemctl restart weknora.service
```

### Linux 本机的 LM Studio（只监听 127.0.0.1）

容器里的 `127.0.0.1` 是容器自己，不能直接访问 Linux 宿主机回环上的 LM Studio。
安装包包含 `weknora-host-bridge.service`，会自动监听 Docker
`host-gateway`（默认网桥网关，本包使用 `172.30.0.1`），并把连接转发到
宿主机的 `127.0.0.1:1234`：

- LM Studio 保持默认本地监听即可，不需要绑定 `0.0.0.0`，也不需要对局域网开放；
- WeKnora 模型配置里的 Base URL 填 `http://host.docker.internal:1234/v1`；
- 桥接由安装器自动启用，`sudo weknora status` 会显示
  `weknora-host-bridge` 的状态；服务随 WeKnora 启停；
- 桥接端口目前固定为 `1234`；如果 LM Studio 修改了端口，需要同步修改
  `/opt/weknora/scripts/weknora-host-bridge.sh` 里的端口；
- 如果宿主机启用了严格的 firewalld 策略且 Docker 没有自动放行容器到宿主网关，
  需要按单位策略放行 Docker 网段访问宿主 TCP/1234。

验证容器能否到达 LM Studio：

```bash
sudo DOCKER_HOST=unix:///run/weknora/docker.sock /opt/weknora/bin/docker \
  exec weknora-app-1 curl -sS http://host.docker.internal:1234/v1/models
```

## 4. 系统用户与数据可见性

- 服务端数据根（默认 `/srv/weknora`）权限为 0700，归 root；普通系统用户无法
  用文件管理器、`cat` 等方式看到里面的数据库和其他人的文件；
- 普通用户登录操作系统后只能看到自己 home 下的文件；
- Linux 用户要用 WeKnora，需要在 WeKnora 里有一个账号（当前默认开放注册，
  用户可自行注册；管理员可在系统设置里改成仅邀请注册）。这是 WeKnora 的应用层
  身份，不依赖 Linux 的 UID；
- 不要把管理员凭据或 full-access API Key 放到共享目录。普通用户不需要
  `docker` 组权限；
- root/管理员始终能读服务端全部数据；这不能由安装包消除。

## 5. 远程访问和 Web UI

默认只监听 loopback。测试时可以从自己的机器做 SSH 端口转发：

```bash
ssh -L 18081:127.0.0.1:18081 -L 18080:127.0.0.1:18080 root@<服务器IP>
# 然后本机浏览器打开 http://127.0.0.1:18081
```

如果让内网直接访问：

1. 安装时用 `--bind-address 0.0.0.0 --public-url http://<服务器IP>:18081`；
2. 在 openEuler 防火墙放行 18080/18081（或按单位策略用反向代理并加 HTTPS）；
3. 这是明文 HTTP，只在可信内网使用；不要直接暴露公网。

## 6. 日常运维

```bash
sudo weknora status          # 服务和健康状态
sudo weknora logs app        # 跟踪日志，可选 app/frontend/postgres/redis/docreader
sudo weknora stop            # 停止容器，数据保留
sudo weknora start
sudo weknora restart
sudo weknora backup          # 停服务 -> 打包数据根 -> 再启动
sudo weknora info            # 地址、数据目录、管理员凭据路径
```

备份包位于 `<数据根>/backups/weknora-data-*.tar.gz`，包含数据库、上传文件、
配置和密钥，权限 0600。恢复首版需手工：停服务、替换/解包数据根、检查 env 中的
路径与密钥、再启动。升级时重跑新 `.run` 包即可；升级前建议先 `weknora backup`。

卸载：

```bash
sudo weknora uninstall                 # 删除程序/服务/镜像缓存，保留数据根
sudo weknora uninstall --purge-data --yes  # 同时删除数据根（不可恢复）
```

卸载不会动目标机已有的系统 Docker（如果以后另外安装）。

## 7. 目录和密钥

```text
/opt/weknora/                      程序、CLI、compose、文档（root）
/var/lib/weknora/engine/           本包专用 Docker daemon 的镜像/容器数据
/etc/weknora/instance.env          数据根和端口
/etc/weknora/daemon.json           专用 Docker daemon 配置
/run/weknora/docker.sock           仅 root 可访问的 Docker socket
<数据根>/
  config/weknora.env               所有密码/AES/JWT/docreader token（0600）
  config/config.yaml               WeKnora 配置
  pgdata/                          PostgreSQL（ParadeDB）数据
  redis/                           Redis AOF
  files/                           上传文件
  secrets/admin-login.txt          管理员登录信息（0600）
  logs/  backups/
```

`SYSTEM_AES_KEY` 用于加密数据库里的模型/API 凭据；丢失后已有加密数据无法解密。
不要随意删除或重新生成 `weknora.env`。备份数据根时必须连 `config/` 一起备份。

## 8. 首版已知限制

- 支持 x86_64 与 aarch64 的 openEuler 24.03 尝试；另提供麒麟 V10 x86_64/ARM64 试用包；
  麒麟 V10 SP1 ARM64 现场已发现 KYSEC 执行控制拦截并已加入适配，但完整安装、容器，
  KYSEC 站点策略和 64K 页内核仍需实机验证；统信 UOS 未包含；
- 必须使用本包安装的专用 rootful Docker daemon，不能配置成无 Docker/rootless；
- 安装器要求主机有 `iptables`、`curl`、systemd；缺少时会在 preflight 阶段停止；
  openEuler 防火墙/内核模块差异需按目标机实际情况调整；
- 若目标机已有系统 Docker，本包使用独立 socket/镜像库/网桥，但仍会操作宿主
  iptables 规则；首次部署建议在干净机器上测试；
- DSH 插件在当前交付包中未包含 Linux 多空间适配；本版请先用 Web UI 验证共享
  空间/知识库共享，再推进 DSH 接入；
- 没有 TLS、LDAP/AD/OIDC 集成；用户账号由 WeKnora 自己做；
- 管理员密码重置、恢复脚本、统信 UOS 适配属于后续版本；麒麟 V10 仍需按目标机
  安全策略做上线前验证。
