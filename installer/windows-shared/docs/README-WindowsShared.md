# WeKnora Shared Windows 安装包（WSL2 + 标准版共享实例）

这个安装包在 Windows 上安装**一套** WeKnora 标准版共享实例，供同一台 Windows
机器上的多个系统用户共用。应用层与 Linux 共享版一致：同一个标准版镜像、
PostgreSQL/ParadeDB、Redis、docreader、Web UI、空间成员、组织/共享空间和
知识库共享。

> 首版说明：这是 WSL2 承载的标准版共享包，不依赖 Docker Desktop。WeKnora
> 的 compose 栈、管理员开户、WSL 导入、Windows 服务和端口转发已在本机管理员
> 环境验证；**安装账户注销后由 Windows 服务承载的跨 Windows 用户访问仍需在
> 目标环境确认**。

## 1. 前置条件

- Windows 10（2004/19041 及以上，建议 21H2+）或 Windows 11，x64；
- 管理员权限；
- CPU 虚拟化（VT-x/AMD-V）已在 BIOS/UEFI 中开启；
- 安装器会在需要时启用 WSL2 功能并安装随包的 WSL 运行时 MSI；
  若启用功能需要重启，重启后用同一个管理员账号再次运行安装包；
- 目标盘至少 20–30 GB 可用空间，数据目录必须在本地固定磁盘（不要放网络盘）；
- 不需要 Docker Desktop，不需要 Windows 容器。
- 运行安装器的 Windows 账户不能是禁用账户。安装器按账户类型选择启动方式：
  - **本地/域账户**：注册 Windows 服务，安装时会要求输入该账户的 Windows
    密码（不是 Windows Hello PIN）；
  - **Microsoft 账户**：注册无密码的 S4U 计划任务，并带 1 分钟自愈触发，
    不需要输入服务密码，也不需要把 Microsoft 账户作为 Windows 服务登录。

## 2. 安装

管理员运行：

```powershell
.\WeKnora-Shared-Setup-v0.9.1.exe
```

安装向导会要求选择数据目录，默认 `C:\ProgramData\WeKnoraShared`。
如果是本地/域账户，安装时还会要求输入**运行安装器的 Windows 管理员账户密码**；
这个密码只供 Windows 服务管理器启动后台服务使用，不要填写 WeKnora 的管理员
密码或 Linux root 密码。如果是 Microsoft 账户，则使用无密码 S4U 计划任务，
不会要求输入服务密码。
安装器会：

1. 把随包的专用 WSL2 发行版导入 `<数据目录>\wsl`（VHDX 虚拟磁盘）；
2. 在 WSL 中初始化 `/srv/weknora`、生成密钥、加载离线镜像、启动标准版服务；
3. 生成管理员账号和密码；
4. 注册后台启动方式：本地/域账户注册名为 `WeKnoraSharedService` 的 Windows
   服务；Microsoft 账户注册 `WeKnoraShared` S4U 计划任务（开机、任意用户登录、
   每 1 分钟自愈），都不依赖安装账户保持登录；
5. 通过 Windows 回环端口转发，把服务暴露给本机所有 Windows 用户。

重新运行同版本安装包时，安装器会复用现有的 `WeKnoraShared` 发行版，但会停止
该实例，从新包的 `rootfs.tar` 中原地刷新 `/opt/weknora` 下的程序文件、启动脚本、
Compose 和 Docker 二进制，同时保留 `<数据目录>\wsl` 的数据盘、`/srv/weknora`
数据和已加载的 Docker 镜像库。跨版本（`VERSION` 不同）仍会拒绝原地替换。
旧版使用的 `WeKnoraShared` 计划任务会在升级时停止并删除，再按账户类型注册
Windows 服务或 S4U 任务；数据和 WSL 发行版保留。

安装完成后：

```text
Web UI:   http://127.0.0.1:18081
管理员:   <数据目录>\admin-login.txt（只有 Administrators/当前管理员可读）
```

默认 API 端口为 18080、UI 端口为 18081；如果安装时端口已被占用，安装器会自动选择空闲端口，
实际端口写入 Web UI、状态文件和管理 CLI。如果 18080/18081 被 WeKnora Lite 等程序占用，请以
“Administrator credentials”或“Open WeKnora”快捷方式中的实际端口为准。

## 3. 多个 Windows 用户如何共享

- 所有 Windows 用户打开同一个 `http://127.0.0.1:<UI端口>`；
- `WeKnoraShared` WSL 发行版只属于运行安装器的 Windows 账户，其他 Windows
  用户看不到它也不需要它；本地/域账户使用 `WeKnoraSharedService` Windows
  服务，Microsoft 账户使用带自愈触发的 S4U 任务，都会在安装账户注销后
  继续尝试拉起服务；
- 每个 Windows 用户使用自己的 WeKnora 账号，不使用共享的全权 API Key；
- 管理员在 WeKnora 里创建一个团队空间，把用户作为成员加入，即共享该空间的
  知识库；跨空间共享则建“组织（共享空间）”，把知识库共享到组织；
- 普通 Windows 用户不需要管理员权限、不需要 WSL、不需要 Docker；他们只能通过
  页面/API 按 WeKnora 权限访问；服务器的数据库和文件都在管理员目录下的 VHDX 中，
  普通用户不能用资源管理器读取；
- root/管理员始终可以读全部服务端数据；这是共享实例的边界。

注意：**不要给每个 Windows 用户各导入一个 WSL 发行版**，那样是各自独立的数据库，
互相不能原生共享。必须公用安装器创建的这一个实例。

## 4. 数据与备份

```text
<数据目录>\
  wsl\ext4.vhdx           WSL 发行版和数据（WeKnora 数据在 VHD 内的 /srv/weknora）
  tools\nssm.exe          Windows 服务包装器（NSSM 2.24，public domain）
  admin-login.txt         管理员登录信息（受限 ACL）
  logs\                   安装、服务和启动日志
  backups\                备份包
```

数据在管理员选择的目录里的 WSL ext4 虚拟磁盘中，而不是散落的 Windows 文件。
这样做是因为 PostgreSQL/Redis 直接绑定到 NTFS 目录容易遇到权限、锁和性能问题。

```powershell
# 停服务、打包 /srv/weknora、再启动（备份包在 <数据目录>\backups）
powershell -ExecutionPolicy Bypass -File "C:\Program Files\WeKnora Shared\scripts\weknora-windows.ps1" backup
```

备份包含数据库、上传文件、配置和密钥，请按机密文件保管。

## 5. 日常管理

```powershell
$cli = "C:\Program Files\WeKnora Shared\scripts\weknora-windows.ps1"
powershell -ExecutionPolicy Bypass -File $cli info
powershell -ExecutionPolicy Bypass -File $cli status
powershell -ExecutionPolicy Bypass -File $cli start
powershell -ExecutionPolicy Bypass -File $cli stop
powershell -ExecutionPolicy Bypass -File $cli restart
powershell -ExecutionPolicy Bypass -File $cli open
powershell -ExecutionPolicy Bypass -File $cli credentials
powershell -ExecutionPolicy Bypass -File $cli logs
powershell -ExecutionPolicy Bypass -File $cli backup
```

启动/停止/备份需要管理员 PowerShell。`open` 打开 Web UI，`credentials` 打印
管理员凭据。后台启动方式按 Windows 账户类型确定：

- **本地/域账户**：`WeKnoraSharedService` Windows 服务，由服务管理器保存运行
  账户凭据并开机启动。修改该账户密码后需要重新运行安装器更新服务凭据。
- **Microsoft 账户**：`WeKnoraShared` S4U 计划任务，不需要密码；开机、任意
  用户登录和每 1 分钟重复触发都会确保任务运行，服务管理器不会用 Microsoft
  账户做服务登录。不需要也没必要在这里输入 PIN 或 Microsoft 密码。

查询当前状态：

```powershell
Get-Service WeKnoraSharedService
Get-ScheduledTask -TaskName WeKnoraShared
```

如果之前安装的 Windows 服务因登录失败（事件 7038）而没有启动：

- Microsoft 账户：运行下面的内置任务修复脚本，它会删除失败的服务，改为
  无密码 S4U 计划任务，不删除数据；
- 本地/域账户：运行服务修复脚本，重新输入该账户密码（不是 PIN）。

```powershell
powershell -ExecutionPolicy Bypass -File "C:\Program Files\WeKnora Shared\scripts\repair-windows-use-task.ps1"
powershell -ExecutionPolicy Bypass -File "C:\Program Files\WeKnora Shared\scripts\repair-windows-service.ps1"
```

### 访问 Windows 上的 LM Studio

后台服务会自动把 Windows 的 `127.0.0.1:1234`（LM Studio 默认 API 端口）
桥接到 WSL，并让容器内的 `host.docker.internal` 始终指向 Windows 宿主机。
这个映射在每次 WSL 启动时重新计算，不需要手工填写会变化的 Windows IP。

- 在 LM Studio 里加载 Embedding 模型并启动本地服务器即可，**不需要**打开
  “Serve on Local Network”，LM Studio 可以继续只监听 Windows 的 `127.0.0.1:1234`；
- WeKnora 的模型配置里，Embedding（以及需要时 LLM）Base URL 填
  `http://host.docker.internal:1234/v1`；
- 该桥接只监听 Windows 的 WSL 虚拟网卡地址，防火墙规则只放行 `172.16.0.0/12`
  （WSL 使用的私有网段）；
- 后台服务退出时桥接会移除。当前桥接端口固定为 `1234`；如果修改 LM Studio
  监听端口，需要同步修改服务启动脚本里的桥接端口。

## 6. 卸载 / 删除数据

在“应用和功能”里卸载或运行安装目录的卸载程序。卸载时会弹出一个确认框：

> **Delete all WeKnora data too?**（同时删除全部 WeKnora 数据吗？）

默认按钮是 **No**：

- **Yes**：删除 `WeKnoraSharedService` 和/或 `WeKnoraShared` 计划任务、端口转发，停止并注销
  `WeKnoraShared` WSL 发行版，删除整个数据目录（知识库、文件、密钥、备份）
  和安装状态；不可恢复。程序文件随后由卸载程序删除。
- **No**：删除 Windows 服务和/或计划任务、端口转发和程序文件，**保留** WSL 发行版、数据目录、
  知识库数据和安装状态，便于以后重装恢复。

两种选择都会停止正在运行的 WSL 实例。静默卸载（`/SILENT`、`/VERYSILENT`）
不会弹框，等同默认的 **No**（保留数据）。

也可以先手工彻底删除（适合脚本化或静默环境）：

```powershell
powershell -ExecutionPolicy Bypass -File "C:\Program Files\WeKnora Shared\scripts\weknora-windows.ps1" purge -Yes
```

`purge` 会注销 `WeKnoraShared` WSL 发行版并删除数据目录，不可恢复。执行前先备份。
之后再运行卸载程序删除程序文件；卸载框里选 No 即可，因为数据已经删掉了。

## 7. 已知限制

- 只支持 Windows 10/11 x64 + WSL2；Windows Server 的 WSL2 支持差异较大，服务器
  场景建议直接用 Linux 共享版虚拟机/物理机；
- 只能本机 Windows 用户通过回环访问；要让局域网其他机器访问，需要额外配置
  Windows 端口转发/防火墙以及可访问的 `FRONTEND_BASE_URL`，首版未自动开放；
- 多个 Windows 机器各自安装是独立实例，不能自动共享知识库；跨机器共享请统一
  连接一台 Linux 共享服务器；
- 当前 Linux 包和本 Windows 包都**尚未包含**标准版多空间/共享的 DSH 插件适配；
  本版先用官方 Web UI 验证共享空间和知识库共享；
- 本地/域账户的 Windows 服务运行在安装器使用的账户下；该账户不能被禁用/删除。
  修改该账户密码后需要重新运行安装包更新服务凭据。Microsoft 账户使用无密码
  S4U 计划任务，不经过 Windows 服务登录，不需要 PIN/Microsoft 密码；
- 不包含 TLS、AD/OIDC、LDAP；默认是可信内网的明文 HTTP；
- 已有 Windows Lite 安装包是“每用户 Lite、无共享”的旧形态，可以和本包并存，
  但两者不是同一个实例；本包不会迁移旧 Lite 的 SQLite 数据。
- 同版本重新安装会原地刷新已有 WSL 发行版中的 `/opt/weknora` 程序文件；跨版本
  仍不会自动迁移，升级前请先备份并按发行说明处理。

## 8. 首次验证建议

1. 用管理员运行安装器，完成后读取 `<数据目录>\admin-login.txt`；
2. 用浏览器打开 `http://127.0.0.1:<UI端口>`，用管理员邮箱和密码登录；
3. 配置对话模型和 Embedding 模型；
4. 建团队空间，邀请另一个 Windows 用户注册/登录，并在另一个 Windows 账号下
   打开同一个 Web UI 验证可见性；
5. 上传一份 PDF，确认 docreader 解析和检索链路；
6. 重启 Windows，确认 `WeKnoraSharedService` 或 `WeKnoraShared` 计划任务能自动
   拉起服务，数据和管理员账号仍在；
7. 在“服务”或“任务计划程序”里确认对应启动项的状态；若没有启动，检查
   `<数据目录>\logs\boot-task.log` 和 `logs\install.log`。
