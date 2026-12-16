# WeKnora 知识库（DSH 插件）

让 DSH 把一个**本机 WeKnora Lite** 当作知识库引擎使用：插件在激活时确保 WeKnora 在后台运行，
向智能体提供建库/改库/上传/解析/查分块/FAQ/检索/删除工具；不打开任何 WeKnora 页面。

## 它做什么

- **后台拉起**：调用安装目录里的 `scripts\user-start.ps1`（无窗口、只看 `127.0.0.1`），
  等 `/health` 就绪；`autoStart` 为 false 时只使用已运行的实例。
- **凭据**：读取 `%LOCALAPPDATA%\WeKnora Lite\credentials.json` 里的 API Key（由启动器自动开户生成）。
- **回收**：插件卸载/退出时调用 `scripts\user-stop.ps1`（`stopOnDispose` 控制）。

## 工具

| 工具 | 作用 |
|---|---|
| `knowledge_bases` | 列出知识库（id / 名称 / 类型） |
| `knowledge_create_base` | 新建知识库（`document` / `faq` / `wiki`），返回 id |
| `knowledge_update_base` | 改名字、描述、分块大小与重叠 |
| `knowledge_delete_base` | 删除知识库及其全部内容 |
| `knowledge_upload` | 把本机文件上传进指定知识库（异步解析） |
| `knowledge_documents` | 列出文档及其解析状态 |
| `knowledge_delete_document` | 删除单个文档及其分块 |
| `knowledge_reparse_document` | 对单个文档重跑解析 |
| `knowledge_chunks` | 查看某个文档切出的分块 |
| `knowledge_faq_add` | 给 FAQ 知识库添加问答条目 |
| `knowledge_faq_entries` | 列出 / 关键词筛选 FAQ 条目 |
| `knowledge_wiki_pages` | 列出 / 搜索 wiki 页面 |
| `knowledge_search` | 混合检索，返回相关分块与来源 |

典型顺序：`knowledge_bases` →（没有就 `knowledge_create_base`）→ `knowledge_upload` →
轮询 `knowledge_documents` 直到 `completed` → `knowledge_search`。

FAQ 库不接受文件上传，条目用 `knowledge_faq_add` 添加；Wiki 库靠上传文档生成页面，
用 `knowledge_wiki_pages` 读取。

## 配置

在 profile 的 patch 里改这一行的 `config`：

```yaml
config:
  installDir: 'C:\Program Files\WeKnora Lite'   # 安装目录
  autoStart: true                               # 是否自动拉起
  startTimeoutSec: 120                          # 等就绪的上限
  stopOnDispose: true                           # 插件卸载时停掉实例
```

## 前置条件与限制

- 必须先装好 WeKnora Lite 安装包（`WeKnora-lite.exe` 与 `scripts\` 存在）；
- 只支持 Windows（读取 `%LOCALAPPDATA%`，用 PowerShell 启动）；
- PDF/Office 解析依赖 docreader 已在本机 50051 运行，否则上传后解析会失败；
- 模型由外部推理服务提供，插件不负责配置模型（安装器首次启动会调用 `model-config.ps1`）；
- 实例仍只监听 `127.0.0.1`，维护页地址见 `instance.json` 的 `port`。
- 检索参数（rerank、同义词、标签过滤）、文件下载、文件夹、标签、分享仍只在引擎自带的
  网页里；工具只覆盖「建库 / 上传 / 解析 / 检查 / 删除」这条主线。

## 卸载

移除 bundle 后，插件注册的工具随之消失；WeKnora 实例在 `stopOnDispose` 为 true 时被停止，
数据保留在 `%LOCALAPPDATA%\WeKnora Lite` 与用户选择的数据目录。
