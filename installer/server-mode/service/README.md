# WinSW 服务壳（必须自行放入）

安装器用 [WinSW](https://github.com/winsw/winsw) 把 `WeKnora-lite.exe` 包装成 Windows 服务
（普通控制台程序不能直接 `sc create`，会报 1053）。

## 放什么

把 **WinSW v2.12.0 x64** 重命名为 `WeKnoraLite.exe`，放到本目录：

```
installer\service\
├─ WinSW.exe            ← 构建脚本读取这个文件，复制成 payload\service\WeKnoraLite.exe
├─ WeKnoraLite.xml.template
└─ README.md（本文件）
```

下载地址（构建机需联网）：

<https://github.com/winsw/winsw/releases/download/v2.12.0/WinSW-x64.exe>

校验：文件应约 1.5–2 MB，`Get-FileHash` 记录哈希后可留档。

## 为什么是 v2 不是 v3

- v2 只依赖 .NET Framework 4.6.1（Windows 10/Server 2019 自带），目标机无需装运行时；
- v3 需要 .NET 8 运行时（或 self-contained 更大的包）。

## 服务配置

安装时 `configure.ps1` 会渲染 `WeKnoraLite.xml.template` → `WeKnoraLite.xml`，包含：

- 可执行文件与工作目录（工作目录必须是安装目录，`migrations/sqlite` 是相对路径）；
- `ENV_FILE` 指向安装目录的 `.env.lite`；
- 日志按 10 MB 滚动、保留 8 个；
- 失败自动重启（10 秒后），1 小时无故障则重置计数；
- 停止超时 30 秒。

> 注意：WinSW 停止服务是 TerminateProcess，不会给 Go 进程发 Ctrl+C。SQLite 是 WAL 模式，
> 异常终止后下次启动自动恢复，数据安全；但正在解析的文档可能停在 processing，由启动后的
> housekeeping 回收。

## 手工安装/卸载（排障用）

```powershell
$app = "C:\Program Files\WeKnora Lite"
& "$app\service\WeKnoraLite.exe" install
& "$app\service\WeKnoraLite.exe" start
& "$app\service\WeKnoraLite.exe" status
& "$app\service\WeKnoraLite.exe" stop
& "$app\service\WeKnoraLite.exe" uninstall
```
