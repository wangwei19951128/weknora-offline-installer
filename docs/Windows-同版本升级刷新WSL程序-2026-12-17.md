# Windows 同版本重新安装未刷新 WSL 程序文件修复（2026-12-17）

> 后续更新：现场发现安装账户注销后新 Windows 用户无法访问。为避免依赖
> Windows 用户登录/计划任务，已将 Windows 包改为真正的 Windows 服务方式；
> 见
> [`Windows-多用户访问与任意用户登录触发修复-2026-12-17.md`](Windows-多用户访问与任意用户登录触发修复-2026-12-17.md)
> 和
> [`Windows-共享服务化改造-2026-12-18.md`](Windows-共享服务化改造-2026-12-18.md)。

## 现象

现场 Windows 部署使用新生成的 `WeKnora-Shared-Setup-v0.9.1.exe` 重新运行安装包后：

- WeKnora 容器可以启动；
- 但 Embedding 模型测试在 `172.30.0.1:1234` 被拒绝；
- 在 WSL 中检查发现旧启动脚本没有宿主地址映射：

```bash
grep -n WK_WINDOWS_HOST_IP /opt/weknora/scripts/weknora-wsl-boot.sh
# 无输出
```

容器检查显示：

```text
["host.docker.internal:host-gateway"]
```

## 根因

Windows 安装器在检测到已有 `WeKnoraShared` WSL 发行版且 `VERSION` 相同时，会直接复用
该发行版，只更新 Windows 侧的安装脚本和数据，不会把新包 `rootfs.tar` 中的
`/opt/weknora` 程序文件重新写入选定的 WSL 发行版。因此：

- 新包中的 `weknora-wsl-boot.sh` 没有进入旧 WSL 发行版；
- 旧脚本不会设置 `WK_WINDOWS_HOST_IP`；
- Compose 使用回退值 `host-gateway`，Docker 把它解析为专用 Docker 网桥网关
  `172.30.0.1`；
- 而 Windows 侧的 1234 端口桥接在 WSL 默认网关（例如此现场的 `172.17.176.1`）上，
  于是 Embedding 请求被发到错误的 `172.30.0.1:1234`。

这是安装器的升级路径缺陷，不是 WeKnora 模型配置把地址写死。README 此前也把
“不原地升级已有 WSL 发行版”列为已知限制，现改为同版本重装会刷新程序文件。

## 修复

`install-windows-shared.ps1` 对已有同版本 WSL 发行版增加了程序刷新流程：

1. 停止 `WeKnoraShared` 计划任务并移除临时端口代理；
2. `wsl --terminate WeKnoraShared` 并等待其停止；
3. 从新包的 `wsl\rootfs.tar` 只提取 `./opt/weknora`，覆盖程序文件、启动脚本、
   Compose、Docker 二进制和版本文件；
4. 排除 `./opt/weknora/images`，保留 `<数据目录>\wsl` 的 Docker 数据盘、
   已加载镜像、容器数据以及 `/srv/weknora` 数据；
5. 重新执行更新后的启动脚本并启动计划任务。

同时更新了 Windows 安装说明：

- 同版本重新安装会原地刷新 WSL 内程序文件；
- 跨 `VERSION` 仍会拒绝原地替换，需要按发行说明迁移。

## 新 Windows 包

```text
dist\WeKnora-Shared-Setup-v0.9.1.exe
SHA256 851e8f46936f831a9039ceeb9ca5bb9b976273465ccf52ea5f72da84912c407b
```

包已使用原自签名证书重新签名。

## 验证

- PowerShell 安装脚本语法检查通过；
- 从 `rootfs.tar` 提取 `/opt/weknora`（排除镜像 tar）的命令已在 WSL 中验证；
- PowerShell 向 WSL 传递含空格路径的 tar 参数已验证；
- 安装包已重新构造并通过签名步骤；
- 目标 Windows 机器上的完整升级路径仍待现场复验。

## 现场复验

用新的 Windows 安装包覆盖安装即可，不需要删除 WSL 发行版或数据。安装器会刷新
WSL 内程序文件并重启服务；安装完成后检查：

```bash
wsl -d WeKnoraShared -u root -- grep -n WK_WINDOWS_HOST_IP /opt/weknora/scripts/weknora-wsl-boot.sh
```

应有输出。再检查：

```bash
wsl -d WeKnoraShared -u root -- env DOCKER_HOST=unix:///run/weknora/docker.sock /opt/weknora/bin/docker inspect weknora-app-1 --format "{{json .HostConfig.ExtraHosts}}"
```

结果应指向当前 WSL 默认网关（例如此现场的 `172.17.176.1`），而不是 `172.30.0.1`。
Embedding Base URL 保持 `http://host.docker.internal:1234/v1`。
