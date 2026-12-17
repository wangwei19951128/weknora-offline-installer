# 麒麟 V10 SP1 runc 1.4.3 兼容修复记录（2026-12-17）

## 现场现象

KYSEC 修复后，Docker 守护进程可以启动，离线镜像也能加载，容器创建阶段继续失败：

```text
Container weknora-docreader-1 Error response from daemon: failed to create task for container:
failed to create shim task: OCI runtime create failed: runc create failed:
unable to start container process: error during container init:
can't mask dir "/proc/acpi": mount src=tmpfs, dst=/proc/acpi, flags=MS_RDONLY,
data=nr_blocks=1,nr_inodes=1: invalid argument
```

目标环境仍为：

```text
os=Kylin V10 SP1 architecture=aarch64 kernel=5.4.18 pagesize=4096 cgroup_driver=cgroupfs
```

## 根因

安装包使用的 Docker Engine 29.7.2 静态发行版内置：

- containerd 2.3.3
- runc 1.4.3

runc 从 1.3.6 开始，在屏蔽 `/proc/acpi`、`/proc/scsi` 等目录时，会挂载带
`nr_blocks=1,nr_inodes=1` 参数的只读 tmpfs。较旧的 Linux 5.4 内核（包括麒麟
V10 SP1 的内核）不接受这些参数，返回 `EINVAL`，导致所有容器在 init 阶段失败。

这个问题与 KYSEC 无关；上一轮修复的脚本执行和镜像加载已经走通。

## 修复

- 麒麟 V10 x86_64/aarch64 包把 Docker 自带的 runc 1.4.3 替换为官方 runc v1.3.5；
- Docker Engine 29.7.2 和 containerd 2.3.3 保持不变，避免改动容器存储格式；
- `build/build-linux-package.sh` 增加 `--runc BINARY` 构建参数；`flavor=KylinV10`
  现在必须显式提供 runc，避免重新打出带 runc 1.4.3 的麒麟包；
- 麒麟 V10 包说明中记录该兼容问题和容器报错排查方式。

使用的 runc v1.3.5 二进制 SHA256：

```text
x86_64  66fa8390be8fb3b23dfbb60c767368bb5b51f1acfa88692bbff1a82953d4d9e9
aarch64 bd843d75a788e612c9df286b1fa519a44fcbb7a7b8d01e2268431433cc7c718c
```

## 验证

- 在本机 Ubuntu x86_64 WSL 上，用独立的临时 Docker 守护进程验证了
  Docker 29.7.2 + containerd 2.3.3 + runc 1.3.5 组合：
  - `docker info` 显示 runc `v1.3.5-0-g488fc13e`；
  - 加载并成功运行 `redis:7.0-alpine` 容器。
- 两个麒麟包的嵌入 payload 已做 `gzip -t` 和内部 `SHA256SUMS` 检查；
  payload 内 runc 的架构、哈希和 x86_64 版本的 `runc --version` 已核对。
- 尚未在麒麟 V10 SP1 ARM64 目标机上完成整套安装复验。

## 当前麒麟包

| 目标 | 文件 | 大小（字节） | SHA256 |
|---|---|---:|---|
| 麒麟 V10 x86_64 | `dist\WeKnora-Linux-x86_64-KylinV10-v0.9.1-offline.run` | 2,748,653,250 | `2d5bb884d84ca9e9bd38defeae1d968642a7c264f8a42eaf612ee8a5af2af059` |
| 麒麟 V10 aarch64 | `dist\WeKnora-Linux-aarch64-KylinV10-v0.9.1-offline.run` | 2,571,720,953 | `f33341607113d9adaa0f82d13304ff05f2a681bab13b316502b0029ae6af50e1` |

## 目标机复验

1. 重新运行新的麒麟 V10 aarch64 包；上次失败的安装无需手工删除，安装器是幂等的。
2. 安装器会重启专用 Docker 守护进程。可检查：

   ```bash
   /opt/weknora/bin/runc --version
   ```

   预期为 `runc version 1.3.5`。

3. 再查看：

   ```bash
   systemctl status weknora-docker.service weknora.service
   journalctl -u weknora.service -n 100 --no-pager
   ```

如果容器仍启动失败，请发 `docker info`、`/opt/weknora/bin/runc --version` 以及
`journalctl -u weknora.service` 的最新输出。
