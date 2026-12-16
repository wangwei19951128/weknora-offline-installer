# 复杂 PDF 的解析接入（docreader 外接方案）

> 结论：**docreader 不是"可选的增强"，而是本次场景的必需件。**
> WeKnora Lite 不带 PDF 解析器：`txt/md/csv/json/图片/音频` 由 Go 侧 `SimpleFormatReader` 处理，
> 而 `pdf/docx/doc/xlsx/xls/pptx/ppt/epub/html/mhtml` 全部走 docreader（gRPC :50051）。
> 不接 docreader 又没有 anydoc 时，PDF 上传会解析失败。

---

## 1. 先看清解析链路

```
上传 PDF
  → Go App 选引擎（默认 builtin 的 docreader 路径）
  → docreader（Python, gRPC）
       PDFParser：逐页分类 text / scanned
         · text 页：pdfium 抓文字 + 几何版面重建（多栏、标题、页眉页脚、图表碎屑）
         · scanned 页：渲染成 JPEG（DPI 200，长边 ≤2000）
         · 嵌入图/矢量图：抽取或渲染成图片
  → 回传 Markdown + 图片（inline bytes，**不走共享目录**）
  → Go 侧：图片落地存储 → 对 scanned 页面图做 OCR（VLM / PaddleOCR-VL）→ caption
  → 分块 → embedding → 索引
```

三个对 Windows 部署非常关键的事实：

1. **图片是 inline bytes 回传的**（`image_dir_path` 恒为空，老的共享卷方案已废弃）——
   所以 docreader **可以跑在另一台机器或 WSL 里**，不需要和 Windows 共享文件系统；
2. **docreader 内部零 OCR、零 VLM**：扫描件靠 Go 侧调你的视觉模型。也就是说
   "复杂 PDF 能不能看懂" = docreader 的版面/文本质量 **×** 你的 VLM 能力；
3. **纯 gRPC，没有 HTTP**：健康检查要么用 `grpc_health_probe`，要么只做 TCP 探活。

---

## 2. 方案对比

| 方案 | 复杂度 | 质量 | 适合 |
|---|---|---|---|
| **A. docreader 跑 WSL2（推荐）** | 中（离线导入发行版 + 装依赖） | 官方实现原样 | 目标机支持虚拟化，想省事又不降级 |
| B. docreader 跑内网 Linux 机器 | 低（Linux 上老本行） | 同上 | 内网已有 Linux/容器平台 |
| C. docreader 原生跑在 Windows | 高（依赖踩坑） | 同上，但 Office 类会受限 | 不能开虚拟化、没有 Linux 机器 |
| D. MinerU 自建（HTTP，Go 直连） | 高（模型重、吃 GPU） | 表格/公式最强 | 少数"硬骨头" PDF，按知识库选用 |
| E. PaddleOCR-VL 自建（HTTP） | 高 | 扫描件 OCR 强 | 扫描件为主 |
| F. 只用 VLM OCR + 内置解析 | 低 | 扫描件尚可，版面弱 | 兜底，不建议单独用 |

**推荐组合**：A（默认全量）+ D（对表格/公式密集的知识库按 KB 指定 MinerU）。
引擎是**按知识库**选的，可以混用：大多数库走 docreader，个别库走 MinerU。

> 注意：D/E 是 Go 侧直接 HTTP 调用，**绕过 docreader**；但它们要求目标机跑得动模型服务。
> 而且 Lite 目前只开放了 Simple/外部接入，MinerU 是否在 Lite 的引擎列表里**需要实测**，
> 不确认前不要把 MinerU 作为唯一路径。

---

## 3. 方案 A：docreader 跑 WSL2（推荐）

### 3.1 前置

- Windows 10 21H2+ / 11 / Server 2022，开启 `VirtualMachinePlatform` 与 `Microsoft-Windows-Subsystem-Linux`；
- 离线导入：在一台联网机器上 `wsl --export <发行版> docreader.tar`，目标机
  `wsl --import WeKnoraDocreader D:\WSL\docreader docreader.tar --version 2`；
- 内存限制：`%USERPROFILE%\.wslconfig` 写 `[wsl2] memory=2GB processors=2`，避免 WSL 把整机内存吃掉。

### 3.2 装依赖（发行版内，一次性）

```bash
sudo apt update
sudo apt install -y python3.10 python3.10-venv python3-pip \
    libreoffice-writer libreoffice-calc libreoffice-impress \
    antiword openjdk-17-jre-headless \
    libxinerama1 libfontconfig1 libcairo2 libcups2
curl -LsSf https://astral.sh/uv/install.sh | sh        # 内网就离线拷 uv 二进制
cd /opt/WeKnora/docreader
uv sync --locked
bash scripts/generate_proto.sh
# 只在需要抓网页/HTML 时：
python -m playwright install webkit && python -m playwright install-deps webkit
```

- **只解析 PDF 的话**，LibreOffice / antiword / Java / Playwright 都可以不装（省 1.5 GB、省启动时间）；
  需要 `.doc/.ppt` 或 opendataloader 引擎时再补；
- 内网离线：`uv` 支持 `--offline`，先在联网机器 `uv sync` 好，把 `.venv` 与 uv 缓存一起拷过去。

### 3.3 启动

```bash
# WSL 内 /opt/WeKnora/docreader/start.sh
export GRPC_AUTH_TOKEN=<随机 32 字符>
export DOCREADER_GRPC_PORT=50051
export DOCREADER_GRPC_MAX_FILE_SIZE_MB=200     # 必须与 Windows 侧 MAX_FILE_SIZE_MB 一致
exec /opt/WeKnora/docreader/.venv/bin/python -m docreader.main
```

Windows 侧默认开启 `localhostForwarding`，所以 `127.0.0.1:50051` 就能连到 WSL 里的服务。

### 3.4 Windows 侧配置（写进每个用户的 `env.lite`）

```ini
DOCREADER_ADDR=127.0.0.1:50051
DOCREADER_TRANSPORT=grpc
GRPC_AUTH_TOKEN=<与 WSL 内一致>
MAX_FILE_SIZE_MB=200
WEKNORA_DOCREADER_CALL_TIMEOUT=2h        # 大 PDF 默认 30m 可能不够
WEKNORA_DOCUMENT_PROCESS_TIMEOUT=4h
DOCREADER_PDF_RENDER_DPI=200
DOCREADER_PDF_RENDER_MAX_EDGE=2000
```

> token/TLS 建议开：即使是本机 loopback，也能防止同机其他进程乱调。
> 要跨机器（方案 B）则必须开 `GRPC_TLS_ENABLED` 或至少放在可信内网。

### 3.5 与 WeKnora / DSH 的启动顺序

DSH 插件启动时：**先起 docreader → 等 50051 可连 → 再起 WeKnora → 等 /health**；
停止时反过来：先停 WeKnora，再停 docreader（避免解析中途被掐）。

WSL 的进程管理有个坑：`kill wsl.exe` 不一定会结束 WSL 里的 Linux 进程。建议：

```powershell
# 启动（后台）
Start-Process wsl.exe -ArgumentList "-d","WeKnoraDocreader","--exec","/opt/docreader/start.sh" -WindowStyle Hidden
# 停止（进 WSL 杀进程，再关发行版）
wsl.exe -d WeKnoraDocreader --exec pkill -f "docreader.main"
wsl.exe --terminate WeKnoraDocreader
```

健康检查：Windows 侧没有 gRPC 探针时，用 TCP 连接 `127.0.0.1:50051` 即可（服务起来就监听）；
更严谨的做法是把 `grpc_health_probe.exe`（Go 单文件，官方 release 有 windows-amd64）放进 payload，
用 `-addr=127.0.0.1:50051` 探活。

---

## 4. 方案 B：docreader 跑内网 Linux

与 A 完全相同，只是把 `DOCREADER_ADDR` 指向 `10.x.x.x:50051`。此时：

- 必须开 `GRPC_AUTH_TOKEN`（≥16 字节），最好加 TLS；
- 图片走 inline bytes，**不需要共享存储**，这点比 Docker 时代省心；
- 多副本时 Go 客户端会 `round_robin`（`dns:///` 解析），但单机场景无意义。

---

## 5. 方案 C：原生 Windows（不推荐，但在不能开虚拟化时是唯一路）

依赖大多是 Windows wheel（grpcio / onnxruntime / opencv / pypdfium2 / markitdown 都有），
坑集中在四个外部件：

| 依赖 | 影响 | 处理 |
|---|---|---|
| `textract` | 官方只支持 Linux；导入可能直接失败 | 代码里 `.doc` 的 textract 路径已禁用，可尝试改依赖/打桩；不行就别解析 `.doc` |
| LibreOffice | `.doc/.ppt/.xls` 转换、异常表格归一化 | 装 Windows 版 LibreOffice，设 `LIBREOFFICE_PATH=soffice.exe` 全路径 |
| Java 11+ | opendataloader 引擎（PDF 版面） | 装 JRE 17；否则该引擎不可用，PDF 退回 builtin |
| Playwright WebKit | 仅 URL/HTML 抓取 | 不用网页导入就不装 |

步骤：装 Python 3.10 → 装 uv → `uv sync` → 如导入失败，逐项注释 `parser/registry.py` 里相关引擎
（这会变成一份"本地补丁"，升级要重做）。**能用 WSL 就别走这条。**

---

## 6. 复杂 PDF 的质量策略（比接哪个服务更重要）

1. **按知识库选引擎**：普通文本 PDF → builtin（快）；表格/公式/多栏排版 → MinerU；
   扫描件 → builtin + VLM OCR，或 PaddleOCR-VL。
2. **扫描件质量取决于 VLM**：docreader 只负责把页面渲染成图；配一个视觉模型（Qwen-VL /
   InternVL / PaddleOCR-VL），并在知识库的图片处理里开启 OCR。
3. **强制扫描模式**：文本层是"劣质 OCR 层"（图包全文）时，`pdf_force_scanned=true` 强制走渲染+OCR，
   否则 RAG 会吃进乱码。
4. **参数别一步到位**：`DOCREADER_PDF_RENDER_DPI` 从 200 起，模糊再升；`MAX_EDGE` 越大越吃内存。
5. **验收用真实样例**：准备 20 份用户真实 PDF（扫描/多栏/表格/公式各若干），
   比较"切出来的分块 + 问答引用"是否可用，而不是看是否"解析成功"。

---

## 7. 容量与超时（容易踩）

| 项 | 说明 |
|---|---|
| `MAX_FILE_SIZE_MB` | Go 与 docreader **两端必须一致**，否则大文件在 gRPC 层 `ResourceExhausted` |
| `WEKNORA_DOCREADER_CALL_TIMEOUT` | 默认 30m；几百页扫描件建议 2–4h，且小于文档总超时 |
| 并发 | pdfium 有**全局锁**，同一 docreader 实例内 PDF 解析串行；多用户同时上传会排队 |
| 内存 | 大扫描件渲染 + 图片内联，单次解析峰值可达 1–2 GB；WSL 内存上限别给太小 |
| 版本 | docreader 与 app 用同一个 release tag；新 Go 调 `ReadStream`，旧 docreader 会自动回退 unary `Read` |

---

## 8. 和 DSH 插件的接口约定

插件需要额外管好三件事：

1. **生命周期**：docreader 先起后停；`env.lite` 里的 `DOCREADER_ADDR` 由插件注入，用户无感；
2. **降级**：docreader 没起来时，插件应把上传操作拒掉并给出明确提示（"解析服务未就绪"），
   而不是让任务卡在 processing；
3. **探活**：TCP 连接 + 超时重试（启动约 3–10 秒；首次加载 PDF 引擎更久），
   探活成功后再把 WeKnora 标记为可用。

---

## 9. 验收清单

- [ ] 一份 200 页文字版 PDF：解析成功、目录/标题层级合理、引用能定位到页；
- [ ] 一份多栏论文：左右栏不串行；
- [ ] 一份表格密集 PDF：表格行不糊在一起（不行就对该库切 MinerU）；
- [ ] 一份扫描件：页面图被 OCR、问答能引用到原文；
- [ ] 一份 150 MB 大 PDF：两端 `MAX_FILE_SIZE_MB` 生效、不报 gRPC 超限；
- [ ] 连续上传 5 份：排队不失败、内存不涨爆；
- [ ] 停掉 docreader 后上传：插件给出"解析服务未就绪"，不是无限 processing；
- [ ] 重启电脑：docreader 与 WeKnora 都自动起来，上传即用。

> 目标机完全不联网（气隙）时，docreader 的依赖要预先烤进离线包，
> 见 [`气隙单机部署.md`](气隙单机部署.md)：WSL 预烤 vs 原生裁剪、模型与内存预算、验收清单。
