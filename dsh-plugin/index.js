/**
 * @weknora/dsh-weknora
 *
 * 把本机 WeKnora Lite 当作 DSH 的知识库后端：
 *  - 插件激活时确保实例已启动（调用安装目录里的 user-start.ps1，无窗口）
 *  - 工具直接走 WeKnora REST API（X-API-Key 来自 per-user credentials.json）
 *  - 插件卸载/退出时调用 user-stop.ps1 回收
 *
 * 不依赖任何 @deepseek-ai/* 运行时包：工具定义使用原生 JSON Schema。
 */

import { spawn } from 'node:child_process'
import { spawnSync } from 'node:child_process'
import { appendFile, mkdir, readFile, rm } from 'node:fs/promises'
import { closeSync, openSync } from 'node:fs'
import { existsSync } from 'node:fs'
import { readFileSync } from 'node:fs'
import net from 'node:net'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

export const name = 'weknora'
export const inject = ['tools']

/** 插件自身目录：装机目录里的脚本可能是旧版时，回退到这里自带的辅助脚本。 */
const PACKAGE_DIR = path.dirname(fileURLToPath(import.meta.url))

function findHelperScript(installDir, fileName) {
  const installed = path.join(installDir, 'scripts', fileName)
  if (existsSync(installed)) return installed
  const bundled = path.join(PACKAGE_DIR, 'scripts', fileName)
  if (existsSync(bundled)) return bundled
  return undefined
}

const DEFAULT_CONFIG = {
  installDir: 'C:\\Program Files\\WeKnora Lite',
  autoStart: true,
  startTimeoutSec: 120,
  stopOnDispose: true,
}

/** WeKnora 的知识库类型；空值按 document 处理。 */
const KB_TYPES = ['document', 'faq', 'wiki']

function normalizeKbType(value) {
  const text = String(value ?? '').trim().toLowerCase()
  if (!text) return 'document'
  if (!KB_TYPES.includes(text)) {
    throw new Error(`Unsupported knowledge base type "${value}"; use one of ${KB_TYPES.join(', ')}`)
  }
  return text
}

/** 建完库后告诉调用方这个类型接下来该怎么用。 */
function kbTypeHint(type) {
  if (type === 'faq') {
    return ' FAQ knowledge bases do not accept file uploads: add entries with knowledge_faq_add.'
  }
  if (type === 'wiki') {
    return ' Upload documents to build wiki pages, then read them with knowledge_wiki_pages or knowledge_search.'
  }
  return ''
}

const TEXT_OUTPUT = {
  schema: { type: 'string' },
  render(_args, value) {
    return [{ type: 'text', text: String(value) }]
  },
}

/** Windows 用户目录下的实例文件。 */
function instanceRoot() {
  const local = process.env.LOCALAPPDATA
  if (!local) throw new Error('LOCALAPPDATA is not set; WeKnora plugin supports Windows only')
  return path.join(local, 'WeKnora Lite')
}

function powershellPath() {
  const root = process.env.SystemRoot || 'C:\\Windows'
  return path.join(root, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe')
}

function spawnPowershell(scriptPath, args, { detached = false, env } = {}) {
  // 把子进程 stdout/stderr 落到 plugin-spawn.log，便于诊断启动失败
  let fd
  try {
    const dir = path.join(instanceRoot(), 'logs')
    fd = openSync(path.join(dir, 'plugin-spawn.log'), 'a')
  } catch {
    fd = 'ignore'
  }
  // Electron 下直接 spawn powershell.exe 传含空格路径时容易只起进程不执行脚本：
  // 用 cmd /c 拼一条 verbatim 命令行，Windows 上最可靠。
  const quotedScript = `"${scriptPath}"`
  const cmdLine = [powershellPath(), '-NoProfile', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-File', quotedScript, ...args]
    .map(part => (part.startsWith('"') ? part : `"${part}"`))
    .join(' ')
  logLine(`spawn: ${cmdLine}`)
  const comspec = process.env.ComSpec || 'C:\\Windows\\System32\\cmd.exe'
  const child = spawn(comspec, ['/d', '/s', '/c', `"${cmdLine}"`], {
    windowsHide: true,
    detached,
    stdio: ['ignore', fd, fd],
    windowsVerbatimArguments: true,
    env: env ? { ...process.env, ...env } : process.env,
  })
  if (typeof fd === 'number') {
    try { closeSync(fd) } catch { /* 子进程已持有句柄 */ }
  }
  child.on('error', (error) => {
    logLine(`spawn failed for ${scriptPath}: ${error && error.message}`)
  })
  child.on('exit', (code) => {
    logLine(`child exited (${scriptPath}) code=${code}`)
  })
  child.unref()
  return child
}

/** Best-effort plugin log under the per-user instance directory. */
function logLine(message) {
  try {
    const dir = path.join(instanceRoot(), 'logs')
    mkdir(dir, { recursive: true }).then(() => {
      appendFile(path.join(dir, 'plugin.log'), `${new Date().toISOString()}  ${message}\n`).catch(() => {})
    }).catch(() => {})
  } catch {
    // logging must never break a tool call
  }
}

async function readJson(file) {
  try {
    return JSON.parse(await readFile(file, 'utf8'))
  } catch {
    return undefined
  }
}

/** docreader 的机器级 token；没安装 docreader 时返回空串。 */
function readDocreaderToken() {
  try {
    return readFileSync('C:/ProgramData/WeKnora/docreader-token.txt', 'utf8').trim()
  } catch {
    return ''
  }
}

async function health(port, timeoutMs = 2000) {
  const controller = new AbortController()
  const timer = setTimeout(() => controller.abort(), timeoutMs)
  try {
    const res = await fetch(`http://127.0.0.1:${port}/health`, { signal: controller.signal })
    return res.ok
  } catch {
    return false
  } finally {
    clearTimeout(timer)
  }
}

async function waitFor(predicate, timeoutMs, intervalMs = 1000) {
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    const value = await predicate()
    if (value) return value
    await new Promise(r => setTimeout(r, intervalMs))
  }
  return undefined
}

/**
 * 每个 plugin 激活一个 controller：负责启动/停止与 API 调用。
 */
function createController(config) {
  const cfg = { ...DEFAULT_CONFIG, ...config }
  const root = instanceRoot()
  const instanceFile = path.join(root, 'instance.json')
  const credentialsFile = path.join(root, 'credentials.json')
  let starting
  let lastPort

  function scriptsDir() {
    return path.join(cfg.installDir, 'scripts')
  }

  function exePath() {
    return path.join(cfg.installDir, 'WeKnora-lite.exe')
  }

  async function currentPort() {
    const inst = await readJson(instanceFile)
    if (inst?.port) return Number(inst.port)
    return lastPort
  }

  async function credentials() {
    const cred = await readJson(credentialsFile)
    if (!cred?.apiKey) return undefined
    return cred
  }

  function startEnv() {
    const env = {}
    const token = readDocreaderToken()
    if (token) {
      env.GRPC_AUTH_TOKEN = token
      env.WSLENV = 'GRPC_AUTH_TOKEN'
    }
    // 分词词典：旧版装机目录里可能没有 dict\，有就顺手指过去（新版 user-start 自己也会设）
    const dictDir = path.join(cfg.installDir, 'dict')
    if (existsSync(dictDir)) env.JIEBA_DICT_DIR = dictDir
    return Object.keys(env).length ? env : undefined
  }

  /**
   * 调 user-start.ps1 启动并等到服务 + 凭据就绪。
   * extraArgs 用来传 -DataDir（首次使用由用户选定的数据目录）。
   */
  async function startAndWait(extraArgs = []) {
    if (!existsSync(exePath())) {
      throw new Error(`WeKnora is not installed at ${cfg.installDir}. Install the WeKnora Lite package first.`)
    }
    const startScript = path.join(scriptsDir(), 'user-start.ps1')
    if (!existsSync(startScript)) {
      throw new Error(`Missing ${startScript}; the WeKnora installation looks incomplete.`)
    }
    const child = spawnPowershell(startScript, [...extraArgs, '-Quiet', '-NoAutostart'], { env: startEnv() })
    logLine(`requested startup via ${startScript} (pid ${child.pid})`)
    const deadline = Date.now() + cfg.startTimeoutSec * 1000
    while (Date.now() < deadline) {
      const port = await currentPort()
      if (port && await health(port)) {
        lastPort = port
        logLine(`service healthy on port ${port}`)
        // 服务就绪后启动器还会自动开户，等凭据落盘
        const cred = await waitFor(credentials, 30000)
        if (cred) {
          logLine('credentials available')
          return { port, cred }
        }
        logLine('service healthy but credentials did not appear within 30s')
      }
      await new Promise(r => setTimeout(r, 1500))
    }
    logLine(`startup timed out after ${cfg.startTimeoutSec}s`)
    throw new Error(`WeKnora did not become ready within ${cfg.startTimeoutSec}s. See %LOCALAPPDATA%\\WeKnora Lite\\logs\\bootstrap.log`)
  }

  async function startOnce() {
    return startAndWait()
  }

  /** 首次使用：把用户选定的数据目录交给 user-start，由它建实例并启动。 */
  async function initializeWithDataDir(dataDir) {
    const target = String(dataDir ?? '').trim()
    if (!target) throw new Error('dataDir is required')
    if (!path.isAbsolute(target)) throw new Error('dataDir must be an absolute path')
    // 网络盘上 SQLite 会锁坏，首次选择时就挡掉
    if (/^\\\\/.test(target)) throw new Error('不能把数据目录放在网络共享路径上，请选本机磁盘')
    logLine(`initializing instance with dataDir=${target}`)
    return startAndWait(['-DataDir', target])
  }

  async function ensureReady() {
    const port = await currentPort()
    if (port && await health(port)) {
      lastPort = port
      const cred = await credentials()
      if (cred) return { port, cred }
    }
    // 首次使用必须先由用户选择数据目录，不能静默建到默认位置
    if (!(await readJson(instanceFile))) {
      throw new Error('WeKnora 还没初始化：请在 DSH 左侧「知识库」页面里先选择数据存放位置。')
    }
    if (!cfg.autoStart) throw new Error('WeKnora is not running and autoStart is disabled')
    if (!starting) {
      starting = startOnce().finally(() => { starting = undefined })
    }
    return starting
  }

  async function api(method, endpoint, { body, form } = {}) {
    const { port, cred } = await ensureReady()
    const base = cred.apiBase || `http://127.0.0.1:${port}/api/v1`
    const headers = { 'X-API-Key': cred.apiKey }
    let payload
    if (form) {
      payload = form
    } else if (body !== undefined) {
      headers['Content-Type'] = 'application/json'
      payload = JSON.stringify(body)
    }
    const res = await fetch(base + endpoint, { method, headers, body: payload })
    const text = await res.text()
    if (!res.ok) {
      throw new Error(`WeKnora ${method} ${endpoint} failed (${res.status}): ${text.slice(0, 400)}`)
    }
    if (!text) return {}
    try {
      return JSON.parse(text)
    } catch {
      return text
    }
  }

  function stop() {
    if (!cfg.stopOnDispose) return
    const stopScript = path.join(scriptsDir(), 'user-stop.ps1')
    if (!existsSync(stopScript)) return
    try {
      // -Quiet：插件卸载/重载时不要弹"已停止"的确认框
      spawnPowershell(stopScript, ['-Quiet'], { detached: false })
    } catch {
      // 退出阶段尽力而为
    }
  }

  return {
    ensureReady,
    api,
    stop,
    cfg,
    initialize: initializeWithDataDir,
    instance: () => readJson(instanceFile),
  }
}

/**
 * 保证知识库已绑定 embedding 模型：通过 API 新建的库 embedding_model_id 为空，
 * 文档处理不会回落到默认模型，会报 "model ID cannot be empty"。
 */
async function ensureKbReady(controller, kbId) {
  const detailResponse = await controller.api('GET', `/knowledge-bases/${encodeURIComponent(kbId)}`)
  const detail = detailResponse?.data ?? detailResponse ?? {}
  if (detail.embedding_model_id) return

  const instance = await controller.instance()
  const models = listOf(await controller.api('GET', '/models'))
  const embeddings = models.filter(model => model.type === 'Embedding')
  const chats = models.filter(model => model.type === 'KnowledgeQA')
  const embedding = embeddings.find(model => model.is_default) ?? embeddings[0]
  // 优先真正的对话模型，跳过早期用 embedding 名称占位的记录
  const realChats = chats.filter(model => model.name !== instance?.modelName)
  const chat = realChats.find(model => model.is_default) ?? realChats[0]
    ?? chats.find(model => model.is_default) ?? chats[0]
  const embeddingName = embedding?.name ?? instance?.modelName
  if (!embeddingName) {
    throw new Error('No embedding model is configured for this WeKnora instance. Run model-config.ps1 first.')
  }

  const embeddingParams = embedding?.parameters ?? {}
  const chatParams = chat?.parameters ?? {}
  // 内置模型记录的 base_url 可能为空，回落到 model-config.ps1 写进 instance.json 的端点
  const baseUrl = embeddingParams.base_url || instance?.modelEndpoint || ''
  const body = {
    llm: {
      source: chat?.source ?? embedding?.source ?? 'remote',
      modelName: chat?.name ?? embeddingName,
      baseUrl: chatParams.base_url || baseUrl,
      apiKey: '',
    },
    embedding: {
      source: embedding?.source ?? 'remote',
      modelName: embeddingName,
      baseUrl,
      apiKey: '',
      dimension: embeddingParams.embedding_parameters?.dimension ?? instance?.modelDim ?? 0,
    },
    rerank: { enabled: false },
    multimodal: { enabled: false },
    documentSplitting: { chunkSize: 512, chunkOverlap: 50, separators: ['\n\n', '\n', '。'] },
    nodeExtract: { enabled: false },
    questionGeneration: { enabled: false },
  }
  await controller.api('POST', `/initialization/initialize/${encodeURIComponent(kbId)}`, { body })
  logLine(`knowledge base ${kbId} initialized with embedding ${embeddingName} @ ${baseUrl}`)
}

/**
 * 从 DSH 自己的配置里发现当前对话模型，并在它是本机端点时自动同步给 WeKnora。
 * 云端 provider 会被跳过（气隙目标机必须用本地推理）。
 */
async function inheritChatModel(ctx, controller) {
  try {
    const llm = typeof ctx.get === 'function' ? ctx.get('llm') : undefined
    const settings = typeof ctx.get === 'function' ? ctx.get('settings') : undefined
    const credentials = typeof ctx.get === 'function' ? ctx.get('credentials') : undefined
    if (!llm || !settings) {
      logLine('inherit: llm/settings service unavailable, skip')
      return
    }

    const descriptors = settings.describe() ?? []
    const candidates = []
    for (const descriptor of descriptors) {
      findModelCandidates(descriptor.value, String(descriptor.ns ?? ''), candidates)
    }
    if (candidates.length === 0) {
      logLine('inherit: no model setting found in DSH config')
      return
    }

    const providers = new Set((llm.listProviders?.() ?? []).map(provider => provider.id))
    const configurable = llm.listConfigurableProviders?.() ?? []
    logLine(`inherit: providers=${JSON.stringify([...providers])}`)
    logLine(`inherit: configurable=${JSON.stringify(configurable.map(entry => ({
      provider: entry.provider, ns: entry.settingsNs, url: entry.defaultBaseURL,
    })))}`)
    logLine(`inherit: candidates=${JSON.stringify(candidates.slice(0, 6))}`)
    const localEndpoints = []
    for (const descriptor of descriptors) {
      findLocalEndpoints(descriptor.value, String(descriptor.ns ?? ''), localEndpoints)
    }
    logLine(`inherit: local-endpoints=${JSON.stringify(localEndpoints.slice(0, 8))}`)

    // 每个候选都尝试解析端点，优先选本机/内网的
    const resolved = candidates.map((entry) => {
      const providerEntry = configurable.find(item => item.provider === entry.provider)
      let baseURL = entry.baseURL || providerEntry?.defaultBaseURL || ''
      if (!baseURL && providerEntry?.settingsNs) {
        const descriptor = descriptors.find(item => String(item.ns) === String(providerEntry.settingsNs))
        const value = descriptor?.value ?? {}
        baseURL = value.baseURL ?? value.baseUrl ?? value.endpoint ?? value.url ?? ''
      }
      return { ...entry, baseURL, providerEntry }
    })
    logLine(`inherit: resolved=${JSON.stringify(resolved.map(item => ({
      provider: item.provider, model: item.model, url: item.baseURL,
    })))}`)

    let candidate = resolved.find(item => item.baseURL && isLocalEndpoint(item.baseURL)
      && providers.has(item.provider))
    if (!candidate) {
      // 本地 provider 已配置但没被选为默认模型：从本地端点反查模型名
      const endpoint = localEndpoints[0]
      const parts = String(endpoint.path).split('.')
      const providerId = parts.length >= 2 ? parts[parts.length - 2] : 'local'
      const ns = parts[0]
      const descriptor = descriptors.find(item => String(item.ns) === ns)
      const providerConfig = descriptor?.value?.providers?.[providerId] ?? {}
      logLine(`inherit: local provider config=${JSON.stringify({
        keys: Object.keys(providerConfig),
        model: providerConfig.model ?? providerConfig.modelName ?? providerConfig.defaultModel ?? null,
      })}`)
      let modelName = providerConfig.model ?? providerConfig.modelName ?? providerConfig.defaultModel
      const declared = Array.isArray(providerConfig.models)
        ? providerConfig.models.map(item => (typeof item === 'string' ? item : item?.id ?? item?.name)).filter(Boolean)
        : []
      const chatModels = declared.filter(id => !/embed/i.test(id))
      logLine(`inherit: declared models=${JSON.stringify(declared)}`)
      if (!modelName) {
        // 以端点实际加载的模型为准：LM Studio 里新加载的 instruct 模型往往还没写进 DSH 配置
        try {
          const list = await (await fetch(`${endpoint.baseURL}/models`)).json()
          const ids = (list.data ?? []).map(item => item.id).filter(id => !/embed/i.test(id))
          logLine(`inherit: endpoint models=${JSON.stringify(ids)}`)
          modelName = ids.find(id => /instruct/i.test(id)) ?? ids[0]
        } catch (error) {
          logLine(`inherit: model discovery on ${endpoint.baseURL} failed: ${error.message}`)
        }
      }
      if (!modelName && chatModels.length > 0) {
        modelName = chatModels.find(id => /instruct/i.test(id)) ?? chatModels[0]
      }
      if (!modelName) {
        logLine('inherit: local endpoint found but no chat model could be resolved, skip')
        return
      }
      candidate = {
        provider: providerId,
        model: modelName,
        baseURL: endpoint.baseURL,
        providerEntry: configurable.find(item => item.provider === providerId),
        providerConfig,
      }
    }
    const baseURL = candidate.baseURL
    const providerEntry = candidate.providerEntry
    logLine(`inherit: using DSH model ${candidate.provider}/${candidate.model} @ ${baseURL}`)

    const models = listOf(await controller.api('GET', '/models'))
    const instance = await controller.instance()
    const chats = models.filter(model => model.type === 'KnowledgeQA')
    // 之前的占位模型（用 embedding 模型名顶替）不算真正的对话模型
    const onlyPlaceholders = chats.length > 0 && chats.every(model => model.name === instance?.modelName)
    if (chats.length > 0 && !onlyPlaceholders) {
      logLine('inherit: WeKnora already has a chat model, skip')
      return
    }

    let apiKey = ''
    try {
      const configured = candidate.providerConfig ?? {}
      apiKey = configured.apiKey ?? configured.api_key ?? configured.key ?? ''
      const envName = providerEntry?.nativeAuth?.env?.[0]
      if (!apiKey && envName && credentials) apiKey = (await credentials.resolve(envName))?.value ?? ''
    } catch (error) {
      logLine(`inherit: credential resolve failed: ${error.message}`)
    }

    await controller.api('POST', '/models', {
      body: {
        name: candidate.model,
        type: 'KnowledgeQA',
        source: 'remote',
        parameters: { base_url: baseURL, provider: 'openai', api_key: apiKey },
      },
    })
    logLine(`inherit: added KnowledgeQA ${candidate.model} @ ${baseURL}`)
  } catch (error) {
    logLine(`inherit failed: ${error.message}`)
  }
}

function listOf(response) {
  if (Array.isArray(response)) return response
  for (const key of ['data', 'items', 'list', 'knowledge_bases']) {
    if (Array.isArray(response?.[key])) return response[key]
  }
  return []
}

/** 同源 HTTP 接口：给插件设置页用，避免浏览器跨域问题。 */
function registerWebRoutes(ctx, controller) {
  const pick = (scope) => (scope && typeof scope.get === 'function' ? scope.get('webServer') : undefined)
  const webServer = pick(ctx) ?? pick(ctx.root) ?? pick(ctx.app && ctx.app.root)
  if (!webServer || typeof webServer.register !== 'function') {
    logLine('webServer unavailable; management page API disabled')
    return
  }
  const register = (kind, path, handler) => {
    // 跨插件重载保存 disposer：重载时先释放旧路由，避免 duplicate route 让新代码不生效
    const disposers = (globalThis.__weknoraRouteDisposers ||= new Map())
    const previous = disposers.get(path)
    if (previous) {
      try { previous() } catch { /* 旧路由可能已随旧 server 销毁 */ }
      disposers.delete(path)
    }
    try {
      // 直接注册、不绑定调用方的 effect：接口是机器级能力，不能随某个 agent 作用域销毁
      disposers.set(path, webServer.register({ kind, path, handler }))
    } catch (error) {
      logLine(`route ${path} registration failed: ${error.message}`)
    }
  }
  const query = (req) => new URL(req.url, 'http://local').searchParams

  register('exact', '/api/weknora/status', async (req, res) => {
    const instance = await controller.instance()
    if (!instance) {
      // 首次使用：先让用户在页面上选定数据目录，再建实例
      sendJson(res, 200, {
        ok: false,
        initialized: false,
        suggested: path.join(instanceRoot(), 'data'),
      })
      return
    }
    try {
      const { port } = await controller.ensureReady()
      const docreader = await tcpOpen(50051)
      if (!docreader) startDocreader()
      logLine(`status: ok port=${port} docreader=${docreader}`)
      sendJson(res, 200, { ok: true, initialized: true, port, docreader, docreaderStarting: !docreader })
    } catch (error) {
      logLine(`status: failed ${error.message}`)
      sendJson(res, 503, { ok: false, initialized: true, error: error.message })
    }
  })

  register('exact', '/api/weknora/init', async (req, res) => {
    try {
      if (req.method !== 'POST') { sendJson(res, 405, { error: 'method not allowed' }); return }
      const body = JSON.parse((await readRequestBody(req)).toString('utf8') || '{}')
      const dataDir = String(body.dataDir ?? '').trim()
      if (!dataDir) { sendJson(res, 400, { error: '请选择数据存放位置' }); return }
      logLine(`init: dataDir=${dataDir}`)
      const { port } = await controller.initialize(dataDir)
      logLine(`init: ready on port ${port}`)
      sendJson(res, 200, { ok: true, port })
    } catch (error) {
      logLine(`init failed: ${error.message}`)
      sendJson(res, 500, { error: error.message })
    }
  })

  register('exact', '/api/weknora/pick-folder', async (req, res) => {
    try {
      if (req.method !== 'POST') { sendJson(res, 405, { error: 'method not allowed' }); return }
      // 原生文件夹选择框由 PowerShell 弹出；结果写文件，这里轮询等待用户操作
      // 装机目录可能还是旧版（没这个脚本），回退到插件自带副本
      const script = findHelperScript(controller.cfg.installDir, 'pick-folder.ps1')
      if (!script) {
        throw new Error(`找不到 pick-folder.ps1（已查 ${controller.cfg.installDir}\\scripts 与插件目录）`)
      }
      const dir = instanceRoot()
      await mkdir(dir, { recursive: true })
      const out = path.join(dir, 'folder-choice.txt')
      await rm(out, { force: true })
      spawnPowershell(script, ['-OutFile', out, '-InitialDir', path.join(dir, 'data')])
      const value = await waitFor(async () => {
        try {
          const text = await readFile(out, 'utf8')
          return text === undefined ? undefined : text.trim()
        } catch {
          return undefined
        }
      }, 180000, 500)
      await rm(out, { force: true })
      if (value === undefined) { sendJson(res, 200, { cancelled: true }); return }
      sendJson(res, 200, { path: value })
    } catch (error) {
      sendJson(res, 500, { error: error.message })
    }
  })

  register('exact', '/api/weknora/debug', async (req, res) => {
    const message = query(req).get('m') || ''
    logLine(`ui: ${message}`)
    sendJson(res, 200, { ok: true })
  })

  register('exact', '/api/weknora/bases', async (req, res) => {
    try {
      if (req.method === 'GET') {
        sendJson(res, 200, { bases: listOf(await controller.api('GET', '/knowledge-bases')) })
        return
      }
      if (req.method === 'POST') {
        const body = JSON.parse((await readRequestBody(req)).toString('utf8') || '{}')
        const type = normalizeKbType(body.type)
        const payload = { name: body.name, description: body.description ?? '', type }
        if (type === 'wiki') payload.indexing_strategy = { wiki_enabled: true }
        const created = await controller.api('POST', '/knowledge-bases', {
          body: payload,
        })
        const id = created?.data?.id ?? created?.id
        if (id) await ensureKbReady(controller, id)
        sendJson(res, 200, { id, type })
        return
      }
      if (req.method === 'DELETE') {
        const id = query(req).get('id')
        if (!id) { sendJson(res, 400, { error: 'missing id' }); return }
        await controller.api('DELETE', `/knowledge-bases/${encodeURIComponent(id)}`)
        sendJson(res, 200, { ok: true })
        return
      }
      sendJson(res, 405, { error: 'method not allowed' })
    } catch (error) {
      sendJson(res, 500, { error: error.message })
    }
  })

  register('exact', '/api/weknora/docs', async (req, res) => {
    try {
      const params = query(req)
      const kb = params.get('kb')
      if (!kb) { sendJson(res, 400, { error: 'missing kb' }); return }
      if (req.method === 'GET') {
        const response = await controller.api('GET', `/knowledge-bases/${encodeURIComponent(kb)}/knowledge`)
        sendJson(res, 200, { docs: listOf(response) })
        return
      }
      if (req.method === 'DELETE') {
        const id = params.get('id')
        if (!id) { sendJson(res, 400, { error: 'missing id' }); return }
        try {
          await controller.api('DELETE', `/knowledge/${encodeURIComponent(id)}`)
        } catch {
          await controller.api('DELETE', `/knowledge-bases/${encodeURIComponent(kb)}/knowledge/${encodeURIComponent(id)}`)
        }
        sendJson(res, 200, { ok: true })
        return
      }
      sendJson(res, 405, { error: 'method not allowed' })
    } catch (error) {
      sendJson(res, 500, { error: error.message })
    }
  })

  register('exact', '/api/weknora/reparse', async (req, res) => {
    try {
      if (req.method !== 'POST') { sendJson(res, 405, { error: 'method not allowed' }); return }
      const params = query(req)
      const kb = params.get('kb')
      const id = params.get('id')
      if (!kb || !id) { sendJson(res, 400, { error: 'missing kb or id' }); return }
      await controller.api('POST',
        `/knowledge-bases/${encodeURIComponent(kb)}/knowledge/${encodeURIComponent(id)}/reparse`)
      sendJson(res, 200, { ok: true })
    } catch (error) {
      sendJson(res, 500, { error: error.message })
    }
  })

  register('exact', '/api/weknora/upload', async (req, res) => {
    try {
      if (req.method !== 'POST') { sendJson(res, 405, { error: 'method not allowed' }); return }
      const params = query(req)
      const kb = params.get('kb')
      const name = params.get('name') || 'upload.bin'
      if (!kb) { sendJson(res, 400, { error: 'missing kb' }); return }
      const buffer = await readRequestBody(req)
      await ensureKbReady(controller, kb)
      const form = new FormData()
      form.append('file', new Blob([buffer]), name)
      const response = await controller.api('POST',
        `/knowledge-bases/${encodeURIComponent(kb)}/knowledge/file`, { form })
      sendJson(res, 200, { id: response?.data?.id ?? response?.id ?? null })
    } catch (error) {
      sendJson(res, 500, { error: error.message })
    }
  })
}

function tcpOpen(port, timeoutMs = 800) {
  return new Promise((resolve) => {
    const socket = new net.Socket()
    const done = (value) => { socket.destroy(); resolve(value) }
    socket.setTimeout(timeoutMs)
    socket.once('connect', () => done(true))
    socket.once('timeout', () => done(false))
    socket.once('error', () => done(false))
    socket.connect(port, '127.0.0.1')
  })
}

let docreaderStarting = false

/** 解析服务没在跑时，尝试把 WSL 里的 docreader 拉起来（后台进行，不阻塞响应）。 */
function startDocreader() {
  if (docreaderStarting) return
  docreaderStarting = true
  const run = async () => {
    let token = ''
    try {
      token = (await readFile('C:/ProgramData/WeKnora/docreader-token.txt', 'utf8')).trim()
    } catch { /* 未安装 docreader */ }
    if (!token) { logLine('docreader start skipped: token missing'); return }
    let list = ''
    try {
      list = String(spawnSync('wsl.exe', ['-l', '-q'], { encoding: 'utf8' }).stdout || '').replace(/\0/g, '')
    } catch { /* wsl 不可用 */ }
    const distro = /WeKnoraDocreader\b/.test(list) ? 'WeKnoraDocreader'
      : /WeKnoraDocreaderBuild\b/.test(list) ? 'WeKnoraDocreaderBuild'
        : ''
    if (!distro) { logLine('docreader start skipped: no WeKnora distro'); return }
    try {
      spawn('wsl.exe', ['-d', distro, '-u', 'root', '--', '/opt/WeKnora/run.sh'], {
        windowsHide: true,
        detached: false,
        stdio: 'ignore',
        env: { ...process.env, GRPC_AUTH_TOKEN: token, WSLENV: 'GRPC_AUTH_TOKEN' },
      }).unref()
      logLine(`docreader start requested on ${distro}`)
    } catch (error) {
      logLine(`docreader start failed: ${error.message}`)
    }
  }
  run().catch(() => {}).finally(() => { docreaderStarting = false })
}

/** 在任意配置对象里找 { provider, model } 形状的候选（DSH 各插件配置结构不统一）。 */
function findModelCandidates(value, path = '', out = []) {
  if (!value || typeof value !== 'object' || out.length > 20) return out
  const model = value.model ?? value.modelId
  if (typeof value.provider === 'string' && typeof model === 'string') {
    out.push({ path, provider: value.provider, model, baseURL: value.baseURL ?? value.baseUrl })
  }
  for (const [key, child] of Object.entries(value)) {
    findModelCandidates(child, path ? `${path}.${key}` : key, out)
  }
  return out
}

function isLocalEndpoint(baseURL) {
  try {
    const host = new URL(baseURL).hostname
    return host === '127.0.0.1' || host === 'localhost' || host === '::1'
      || /^10\./.test(host) || /^192\.168\./.test(host) || /^172\.(1[6-9]|2\d|3[01])\./.test(host)
  } catch {
    return false
  }
}

function readRequestBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = []
    req.on('data', chunk => chunks.push(chunk))
    req.on('end', () => resolve(Buffer.concat(chunks)))
    req.on('error', reject)
  })
}

function sendJson(res, status, value) {
  const body = Buffer.from(JSON.stringify(value))
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': body.length,
    'Cache-Control': 'no-store',
  })
  res.end(body)
}

/** 收集配置里所有指向本机/内网的 baseURL（用于诊断继承来源）。 */
function findLocalEndpoints(value, path = '', out = []) {
  if (!value || typeof value !== 'object' || out.length > 20) return out
  for (const key of ['baseURL', 'baseUrl', 'base_url', 'endpoint', 'url']) {
    const candidate = value[key]
    if (typeof candidate === 'string' && isLocalEndpoint(candidate)) {
      out.push({ path: path ? `${path}.${key}` : key, baseURL: candidate })
    }
  }
  for (const [key, child] of Object.entries(value)) {
    findLocalEndpoints(child, path ? `${path}.${key}` : key, out)
  }
  return out
}

function shortId(value) {
  return typeof value === 'string' ? value.slice(0, 12) : String(value)
}

function formatBases(response) {
  const list = listOf(response)
  if (list.length === 0) return 'No knowledge bases yet. Use knowledge_create_base to create one.'
  const lines = list.slice(0, 20).map((kb) => {
    const name = kb.name ?? kb.title ?? '(unnamed)'
    const id = kb.id ?? kb.kb_id
    const type = kb.type ? ` [${kb.type}]` : ''
    return `- ${name}${type}  id=${id}`
  })
  if (list.length > 20) lines.push(`... and ${list.length - 20} more`)
  return lines.join('\n')
}

function formatChunks(response) {
  const chunks = Array.isArray(response?.data) ? response.data : []
  if (chunks.length === 0) return 'No chunks yet. The document may still be parsing, or it parsed to nothing.'
  const header = `total=${response.total ?? chunks.length} page=${response.page ?? 1} page_size=${response.page_size ?? chunks.length}`
  const body = chunks.map((chunk, index) => {
    const content = String(chunk.content ?? '').replace(/\s+/g, ' ').trim()
    return `[${index + 1}] ${content.slice(0, 400)}`
  })
  return [header, ...body].join('\n\n')
}

function formatFaqEntries(response) {
  const page = response?.data ?? {}
  const entries = Array.isArray(page.data) ? page.data : []
  if (entries.length === 0) return 'No FAQ entries yet. Add one with knowledge_faq_add.'
  const lines = entries.slice(0, 20).map((entry) => {
    const answers = Array.isArray(entry.answers) ? entry.answers.join(' | ') : ''
    const flag = entry.is_enabled === false ? ' [disabled]' : ''
    return `- #${entry.id} ${entry.standard_question}${flag}\n  A: ${answers.slice(0, 300)}`
  })
  if (entries.length > 20) lines.push(`... and ${entries.length - 20} more (total=${page.total ?? entries.length})`)
  return lines.join('\n')
}

function formatWikiPages(response) {
  const pages = Array.isArray(response?.pages) ? response.pages : []
  if (pages.length === 0) return 'No wiki pages yet. Upload documents into this wiki knowledge base, then retry.'
  const lines = pages.slice(0, 20).map((page) => {
    const flag = page.status && page.status !== 'active' ? ` [${page.status}]` : ''
    return `- ${page.title ?? page.slug}${flag}  slug=${page.slug}`
  })
  if (pages.length > 20) lines.push(`... and ${pages.length - 20} more (total=${response.total ?? pages.length})`)
  return lines.join('\n')
}

/**
 * 注册所有工具与生命周期。
 * @param {import('@deepseek-ai/cordis').Context} ctx
 * @param {object} config
 */
export function apply(ctx, config) {
  const controller = createController(config)

  const dispose = () => {
    try { controller.stop() } catch { /* 尽力而为 */ }
  }
  if (typeof ctx.effect === 'function') ctx.effect(() => dispose)
  else if (typeof ctx.on === 'function') ctx.on('dispose', dispose)

  // 激活即预热，失败不阻断插件加载：工具调用时会再次报错并给出原因
  controller.ensureReady()
    .then(() => inheritChatModel(ctx, controller))
    .catch(() => {})

  // 同源 HTTP 接口，供设置页的管理界面调用
  registerWebRoutes(ctx, controller)

  ctx.tools.register({
    name: 'knowledge_bases',
    description: 'List the local WeKnora knowledge bases (id, name, type) available to this user.',
    parameters: {
      type: 'object',
      properties: {},
      additionalProperties: false,
    },
    output: TEXT_OUTPUT,
    host: 'independent',
    async execute() {
      const response = await controller.api('GET', '/knowledge-bases')
      return formatBases(response)
    },
  })

  ctx.tools.register({
    name: 'knowledge_search',
    description: 'Search the local WeKnora knowledge bases and return the most relevant chunks with their source document.',
    parameters: {
      type: 'object',
      properties: {
        query: { type: 'string', description: 'Natural-language query or keywords.' },
        knowledge_base_ids: {
          type: 'array',
          items: { type: 'string' },
          description: 'Optional knowledge base ids; omit to search every base.',
        },
        top_k: { type: 'integer', description: 'Maximum chunks to return; defaults to 8.' },
      },
      required: ['query'],
      additionalProperties: false,
    },
    output: TEXT_OUTPUT,
    host: 'independent',
    async execute(args) {
      const body = { query: args.query, top_k: args.top_k ?? 8 }
      if (args.knowledge_base_ids?.length) body.knowledge_base_ids = args.knowledge_base_ids
      const response = await controller.api('POST', '/knowledge-search', { body })
      const chunks = listOf(response)
      if (chunks.length === 0) return 'No matching chunks.'
      return chunks.slice(0, 8).map((chunk, index) => {
        const content = String(chunk.content ?? chunk.text ?? '').trim()
        const source = chunk.knowledge_title ?? chunk.knowledge_name ?? chunk.source ?? ''
        const score = chunk.score ?? chunk.similarity
        const meta = [source && `source=${source}`, score !== undefined && `score=${Number(score).toFixed(3)}`]
          .filter(Boolean).join(' ')
        return `[${index + 1}] ${meta}\n${content.slice(0, 800)}`
      }).join('\n\n')
    },
  })

  ctx.tools.register({
    name: 'knowledge_create_base',
    description: 'Create a knowledge base in the local WeKnora instance and return its id. document takes uploaded files, faq takes question/answer entries, wiki builds pages from uploaded documents.',
    parameters: {
      type: 'object',
      properties: {
        name: { type: 'string', description: 'Human-readable knowledge base name.' },
        description: { type: 'string', description: 'Optional description.' },
        type: {
          type: 'string',
          enum: KB_TYPES,
          description: 'document (files, the default), faq (question/answer entries) or wiki (pages built from documents).',
        },
      },
      required: ['name'],
      additionalProperties: false,
    },
    output: TEXT_OUTPUT,
    host: 'independent',
    async execute(args) {
      const type = normalizeKbType(args.type)
      const payload = { name: args.name, description: args.description ?? '', type }
      // wiki 只是一张"类型"标签，页面生成由 wiki_enabled 索引开关控制
      if (type === 'wiki') payload.indexing_strategy = { wiki_enabled: true }
      const response = await controller.api('POST', '/knowledge-bases', {
        body: payload,
      })
      const id = response?.data?.id ?? response?.id ?? response?.knowledge_base_id
      if (!id) return `Create request accepted: ${JSON.stringify(response).slice(0, 300)}`
      let note = ''
      try {
        await ensureKbReady(controller, id)
      } catch (error) {
        note = ` Model binding failed: ${error.message}. Uploads into it will fail until an embedding model is configured.`
      }
      return `Created ${type} knowledge base ${args.name} (id=${id}).${note}${kbTypeHint(type)}`
    },
  })

  ctx.tools.register({
    name: 'knowledge_update_base',
    description: 'Change a knowledge base name, description, chunk size or chunk overlap. Fields you omit keep their current value.',
    parameters: {
      type: 'object',
      properties: {
        knowledge_base_id: { type: 'string', description: 'Knowledge base id.' },
        name: { type: 'string', description: 'New name.' },
        description: { type: 'string', description: 'New description; an empty string clears it.' },
        chunk_size: { type: 'integer', description: 'Chunk size in characters, for example 512.' },
        chunk_overlap: { type: 'integer', description: 'Overlap between neighbouring chunks in characters, for example 50.' },
      },
      required: ['knowledge_base_id'],
      additionalProperties: false,
    },
    output: TEXT_OUTPUT,
    host: 'independent',
    async execute(args) {
      const body = {}
      if (args.name !== undefined) body.name = args.name
      if (args.description !== undefined) body.description = args.description
      const chunking = {}
      if (args.chunk_size !== undefined) chunking.chunk_size = args.chunk_size
      if (args.chunk_overlap !== undefined) chunking.chunk_overlap = args.chunk_overlap
      if (Object.keys(chunking).length > 0) body.chunking_config = chunking
      if (Object.keys(body).length === 0) {
        throw new Error('Nothing to update: pass name, description, chunk_size or chunk_overlap')
      }
      await controller.api('PATCH', `/knowledge-bases/${encodeURIComponent(args.knowledge_base_id)}`, { body })
      return `Updated ${args.knowledge_base_id}: ${Object.keys(body).join(', ')}.`
    },
  })

  ctx.tools.register({
    name: 'knowledge_delete_base',
    description: 'Delete a knowledge base together with every document, chunk and FAQ entry in it. Irreversible.',
    parameters: {
      type: 'object',
      properties: {
        knowledge_base_id: { type: 'string', description: 'Knowledge base id.' },
      },
      required: ['knowledge_base_id'],
      additionalProperties: false,
    },
    output: TEXT_OUTPUT,
    host: 'independent',
    async execute(args) {
      await controller.api('DELETE', `/knowledge-bases/${encodeURIComponent(args.knowledge_base_id)}`)
      return `Deleted knowledge base ${args.knowledge_base_id}.`
    },
  })

  ctx.tools.register({
    name: 'knowledge_delete_document',
    description: 'Delete one document from a knowledge base, together with its chunks. Irreversible.',
    parameters: {
      type: 'object',
      properties: {
        knowledge_base_id: { type: 'string', description: 'Knowledge base id.' },
        knowledge_id: { type: 'string', description: 'Document id from knowledge_documents.' },
      },
      required: ['knowledge_base_id', 'knowledge_id'],
      additionalProperties: false,
    },
    output: TEXT_OUTPUT,
    host: 'independent',
    async execute(args) {
      await controller.api('DELETE', `/knowledge/${encodeURIComponent(args.knowledge_id)}`)
      return `Deleted document ${args.knowledge_id} from ${args.knowledge_base_id}.`
    },
  })

  ctx.tools.register({
    name: 'knowledge_reparse_document',
    description: 'Re-run parsing for one document, for example after the docreader was fixed or a parser setting changed. Parsing is asynchronous; poll knowledge_documents for the new status.',
    parameters: {
      type: 'object',
      properties: {
        knowledge_base_id: { type: 'string', description: 'Knowledge base id.' },
        knowledge_id: { type: 'string', description: 'Document id from knowledge_documents.' },
      },
      required: ['knowledge_base_id', 'knowledge_id'],
      additionalProperties: false,
    },
    output: TEXT_OUTPUT,
    host: 'independent',
    async execute(args) {
      const kb = encodeURIComponent(args.knowledge_base_id)
      const doc = encodeURIComponent(args.knowledge_id)
      const response = await controller.api('POST', `/knowledge-bases/${kb}/knowledge/${doc}/reparse`)
      const task = response?.data?.task_id ?? response?.task_id
      return `Reparse requested for document ${args.knowledge_id}${task ? ` (task=${task})` : ''}.`
    },
  })

  ctx.tools.register({
    name: 'knowledge_chunks',
    description: 'Show the chunks one document was split into. Use it to check how a document was parsed or why retrieval is missing content.',
    parameters: {
      type: 'object',
      properties: {
        knowledge_id: { type: 'string', description: 'Document id from knowledge_documents.' },
        page: { type: 'integer', description: 'Page number; defaults to 1.' },
        page_size: { type: 'integer', description: 'Chunks per page; defaults to 10.' },
      },
      required: ['knowledge_id'],
      additionalProperties: false,
    },
    output: TEXT_OUTPUT,
    host: 'independent',
    async execute(args) {
      const params = new URLSearchParams({ page: String(args.page ?? 1), page_size: String(args.page_size ?? 10) })
      const response = await controller.api('GET',
        `/chunks/${encodeURIComponent(args.knowledge_id)}?${params.toString()}`)
      return formatChunks(response)
    },
  })

  ctx.tools.register({
    name: 'knowledge_faq_add',
    description: 'Add one question/answer entry to a FAQ knowledge base. The knowledge base type must be faq.',
    parameters: {
      type: 'object',
      properties: {
        knowledge_base_id: { type: 'string', description: 'FAQ knowledge base id.' },
        question: { type: 'string', description: 'The question this entry answers.' },
        answers: {
          type: 'array',
          items: { type: 'string' },
          description: 'One or more answer texts.',
        },
        similar_questions: {
          type: 'array',
          items: { type: 'string' },
          description: 'Optional other phrasings that should match this entry.',
        },
      },
      required: ['knowledge_base_id', 'question', 'answers'],
      additionalProperties: false,
    },
    output: TEXT_OUTPUT,
    host: 'independent',
    async execute(args) {
      const response = await controller.api('POST',
        `/knowledge-bases/${encodeURIComponent(args.knowledge_base_id)}/faq/entry`, {
          body: {
            standard_question: args.question,
            similar_questions: args.similar_questions ?? [],
            negative_questions: [],
            answers: args.answers,
            answer_strategy: 'all',
            is_enabled: true,
          },
        })
      const entry = response?.data ?? {}
      return `Added FAQ entry #${entry.id ?? '?'}: ${entry.standard_question ?? args.question}`
    },
  })

  ctx.tools.register({
    name: 'knowledge_faq_entries',
    description: 'List the entries of a FAQ knowledge base, optionally filtered by keyword.',
    parameters: {
      type: 'object',
      properties: {
        knowledge_base_id: { type: 'string', description: 'FAQ knowledge base id.' },
        keyword: { type: 'string', description: 'Optional keyword to search questions and answers.' },
        page_size: { type: 'integer', description: 'Entries per page; defaults to 20.' },
      },
      required: ['knowledge_base_id'],
      additionalProperties: false,
    },
    output: TEXT_OUTPUT,
    host: 'independent',
    async execute(args) {
      const params = new URLSearchParams({ page_size: String(args.page_size ?? 20) })
      if (args.keyword) params.set('keyword', args.keyword)
      const response = await controller.api('GET',
        `/knowledge-bases/${encodeURIComponent(args.knowledge_base_id)}/faq/entries?${params.toString()}`)
      return formatFaqEntries(response)
    },
  })

  ctx.tools.register({
    name: 'knowledge_wiki_pages',
    description: 'List or search the wiki pages of a wiki knowledge base.',
    parameters: {
      type: 'object',
      properties: {
        knowledge_base_id: { type: 'string', description: 'Wiki knowledge base id.' },
        query: { type: 'string', description: 'Optional text to filter page titles and content.' },
        page_size: { type: 'integer', description: 'Pages per page; defaults to 20.' },
      },
      required: ['knowledge_base_id'],
      additionalProperties: false,
    },
    output: TEXT_OUTPUT,
    host: 'independent',
    async execute(args) {
      const params = new URLSearchParams({ page_size: String(args.page_size ?? 20) })
      if (args.query) params.set('query', args.query)
      const response = await controller.api('GET',
        `/knowledgebase/${encodeURIComponent(args.knowledge_base_id)}/wiki/pages?${params.toString()}`)
      return formatWikiPages(response)
    },
  })

  ctx.tools.register({
    name: 'knowledge_upload',
    description: 'Upload a local file into a WeKnora knowledge base. Parsing happens asynchronously; use knowledge_documents to check status.',
    parameters: {
      type: 'object',
      properties: {
        knowledge_base_id: { type: 'string', description: 'Target knowledge base id.' },
        path: { type: 'string', description: 'Absolute path of the file on this machine.' },
      },
      required: ['knowledge_base_id', 'path'],
      additionalProperties: false,
    },
    output: TEXT_OUTPUT,
    host: 'independent',
    async execute(args) {
      await ensureKbReady(controller, args.knowledge_base_id)
      const buffer = await readFile(args.path)
      const form = new FormData()
      form.append('file', new Blob([buffer]), path.basename(args.path))
      const response = await controller.api('POST', `/knowledge-bases/${encodeURIComponent(args.knowledge_base_id)}/knowledge/file`, { form })
      const id = response?.data?.id ?? response?.id
      return id
        ? `Uploaded ${path.basename(args.path)} (knowledge id=${id}). Parsing is asynchronous.`
        : `Upload accepted: ${JSON.stringify(response).slice(0, 300)}`
    },
  })

  ctx.tools.register({
    name: 'knowledge_documents',
    description: 'List documents in a WeKnora knowledge base together with their parse status.',
    parameters: {
      type: 'object',
      properties: {
        knowledge_base_id: { type: 'string', description: 'Knowledge base id.' },
        limit: { type: 'integer', description: 'Maximum rows to show; defaults to 20.' },
      },
      required: ['knowledge_base_id'],
      additionalProperties: false,
    },
    output: TEXT_OUTPUT,
    host: 'independent',
    async execute(args) {
      const response = await controller.api('GET', `/knowledge-bases/${encodeURIComponent(args.knowledge_base_id)}/knowledge`)
      const list = listOf(response)
      if (list.length === 0) return 'No documents.'
      const limit = args.limit ?? 20
      const lines = list.slice(0, limit).map((doc) => {
        const title = doc.title ?? doc.file_name ?? doc.name ?? '(untitled)'
        const status = doc.parse_status ?? doc.status ?? 'unknown'
        // 完整 id 是删除/重解析/查分块工具的入参，截断会让后续调用失效
        return `- ${title}  status=${status}  id=${doc.id}`
      })
      if (list.length > limit) lines.push(`... and ${list.length - limit} more`)
      return lines.join('\n')
    },
  })
}
