# WeKnora 知识库

This plugin connects DeepSeek Harness to a **local WeKnora Lite** instance: the engine runs headless on
`127.0.0.1`, the plugin starts and stops it, and agents use WeKnora through tool calls instead of a web UI.

## What it does

- **Starts the engine** by running the install directory's `scripts\user-start.ps1` hidden, then waiting
  for `/health`. When `autoStart` is false it only uses an instance that is already running.
- **Uses per-user credentials** from `%LOCALAPPDATA%\WeKnora Lite\credentials.json`, written by the
  installer's automatic provisioning (registration, login, API key creation).
- **Stops the engine** on plugin disposal when `stopOnDispose` is true.

## Tools

| Tool | Purpose |
| --- | --- |
| `knowledge_bases` | List knowledge bases with ids and types. |
| `knowledge_create_base` | Create a knowledge base (`document`, `faq` or `wiki`) and return its id. |
| `knowledge_update_base` | Rename a knowledge base or change its description, chunk size or chunk overlap. |
| `knowledge_delete_base` | Delete a knowledge base and everything in it. |
| `knowledge_upload` | Upload a local file into a knowledge base; parsing is asynchronous. |
| `knowledge_documents` | List documents with their parse status. |
| `knowledge_delete_document` | Delete one document and its chunks. |
| `knowledge_reparse_document` | Re-run parsing for one document. |
| `knowledge_chunks` | Show the chunks one document was split into. |
| `knowledge_faq_add` | Add a question/answer entry to a FAQ knowledge base. |
| `knowledge_faq_entries` | List FAQ entries, optionally filtered by keyword. |
| `knowledge_wiki_pages` | List or search the wiki pages of a wiki knowledge base. |
| `knowledge_search` | Hybrid retrieval over one or more knowledge bases. |

Typical flow: list bases, create one if needed, upload, poll `knowledge_documents` until `completed`,
then `knowledge_search` for answers with sources.

## First use

The plugin never creates the engine's data directory on its own. On a fresh Windows account the
knowledge base page asks where to store the data (with a native folder picker) before the engine is
started; tools report that the engine is not initialized until then. After that, "Maintenance →
Change data folder" moves the data later without losing it.

FAQ knowledge bases do not accept uploads: add entries with `knowledge_faq_add` instead. Wiki
knowledge bases are built by uploading documents, and their pages are read with `knowledge_wiki_pages`.

## Configuration

```yaml
config:
  installDir: 'C:\Program Files\WeKnora Lite'
  autoStart: true
  startTimeoutSec: 120
  stopOnDispose: true
```

## Limitations

- Windows only. It reads `LOCALAPPDATA` and launches Windows PowerShell.
- The WeKnora Lite package must already be installed; the plugin does not ship the engine.
- PDF and Office parsing require a docreader service on `127.0.0.1:50051`; without it uploads fail
  during parsing rather than at upload time.
- Chat and embedding models are provided by a separate local inference service; this plugin does not
  configure them.
- The engine listens on loopback only; there is no page to open, and the maintenance page is reachable
  only from this machine.
- Retrieval configuration (rerank, synonyms, tag filters), file download, folders, tags and sharing
  stay in the engine's own web UI; the tools above deliberately cover create/upload/parse/inspect/delete
  only.
