# WeKnora MCP 接入

把本机 WeKnora 的 **MCP 端点**挂进 DSH。和 `@weknora/dsh-weknora` 那个 REST 插件不同，
这里不写任何运行时代码：只有一个 patch，插入 `@deepseek-ai/dsh-mcp-client`。

## 提供的工具

工具名形如 `mcp__weknora__<name>`：

| 工具 | 作用 |
|---|---|
| `list_knowledge_bases` | 列出知识库 |
| `search_knowledge` | 混合检索，返回分块与来源 |
| `grep_chunks` | 在分块里做正则/字面检索 |
| `list_documents` | 列知识库里的文档 |
| `read_document` | 读整篇文档 |
| `ask` | 由 WeKnora 自己的对话模型做 RAG 回答，带引用 |
| `wiki_search` / `wiki_read_page` / `wiki_index` | wiki 检索与浏览 |

写入类工具（`add_document`、`update_document`、`delete_document`）**没有开启**。

## 端点

- 地址：`http://127.0.0.1:18080/mcp/2de7090a-9152-4ceb-bcea-aa1a8e6a3902`
- 认证：`Authorization: Bearer mcp_...`，token 写在同目录的 `cordis.patch.yml`
- 范围：整个工作空间的知识库；限速 120 次/分钟
- token 只在创建端点时返回一次；需要换 token 时在 WeKnora 网页的「集成 → MCP」里轮换，
  然后把新 token 写进 `cordis.patch.yml`

> 上面是本机这一份的实际值。别的机器不用手工填：安装包里的
> `cordis.patch.template.yml` 由 `installer\scripts\mcp-endpoint.ps1` 渲染，
> 输出到 `%LOCALAPPDATA%\WeKnora Lite\mcp-bundle\weknora-mcp\`，那里才是要装进 DSH 的目录。

## 限制

- **WeKnora 必须已运行**：本 bundle 不负责启动。由 `@weknora/dsh-weknora` 插件负责拉起；
  若单独使用本 bundle，需先跑 `scripts\user-start.ps1`。
- MCP 端点属于当前 Windows 账号的实例（`127.0.0.1` 回环），换账号等于换实例、换 token。
- 只能检索和问答，不能在 DSH 里建库、改分块、重解析——那些用 REST 插件的工具。

## `ask` 的模型依赖

`ask` 走的是端点上配置的 agent（默认 `builtin-quick-answer`），它需要在
`config.model_id` 上绑一个对话模型，否则报
`chat model is not configured: please set model_id on agent <id>`。

本机已绑定到 `qwen2.5-7b-instruct`（`67358731-3d30-4ea1-bed7-34b3a6ed8daf`）。换模型时：

```powershell
PATCH /api/v1/agents/builtin-quick-answer   { "model_id": "<新模型 id>" }
```

## 轮换 token 或重建 patch

1. 轮换：WeKnora 网页「集成 → MCP」→ 对应端点 → 轮换 token，或
   `POST /api/v1/mcp-endpoints/<id>/rotate-token`；
2. 新 token 写回 `cordis.patch.yml` 的 `Authorization` 行；
3. 让 DSH 重载这条插件行（`set_plugin` 对 `mcp-weknora` 置 `enabled: true`）。

`cordis.patch.yml` 含明文 token，已在仓库 `.gitignore` 里；换机器需按上面步骤重新生成。
