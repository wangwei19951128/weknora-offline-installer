window.__ModuleLoader__.load({
  id: '@weknora/dsh-weknora',
  factory(require) {
    const React = require('react')
    const h = React.createElement
    const { useCallback, useEffect, useRef, useState } = React

    const api = async (path, init) => {
      const response = await fetch(path, init)
      const text = await response.text()
      let data
      try { data = text ? JSON.parse(text) : {} } catch { data = { error: text } }
      if (!response.ok) throw new Error(data.error || `HTTP ${response.status}`)
      return data
    }

    const statusOf = (doc) => String(doc.parse_status ?? doc.status ?? '')
    const isBusyDoc = (doc) => /pending|processing|finalizing/i.test(statusOf(doc))

    const KB_TYPE_OPTIONS = [
      { value: 'document', label: '文档' },
      { value: 'faq', label: 'FAQ' },
      { value: 'wiki', label: 'Wiki' },
    ]
    const kbTypeLabel = (value) =>
      KB_TYPE_OPTIONS.find((option) => option.value === value)?.label ?? String(value ?? '')

    // ---------------------------------------------------------------- 样式
    const palette = {
      border: 'var(--color-border, rgba(127,127,127,0.28))',
      subtle: 'var(--color-border-secondary, rgba(127,127,127,0.18))',
      accent: '#2f7ad6',
      danger: '#d9534f',
      ok: '#2e9e5b',
    }
    const s = {
      root: { display: 'flex', flexDirection: 'column', gap: 18, padding: '6px 2px 24px', color: 'inherit' },
      header: { display: 'flex', alignItems: 'center', gap: 10, flexWrap: 'wrap' },
      title: { fontSize: 18, fontWeight: 600, margin: 0 },
      sub: { fontSize: 12, opacity: 0.65 },
      spacer: { flex: 1 },
      card: {
        border: `1px solid ${palette.border}`, borderRadius: 12, padding: 16,
        background: 'var(--color-bg-elevated, rgba(127,127,127,0.05))',
        display: 'flex', flexDirection: 'column', gap: 12,
      },
      cardTitle: { fontSize: 13, fontWeight: 600, opacity: 0.8, margin: 0 },
      row: { display: 'flex', alignItems: 'center', gap: 10 },
      listItem: {
        display: 'flex', alignItems: 'center', gap: 10, padding: '9px 10px',
        borderRadius: 8, border: `1px solid transparent`,
      },
      mono: { fontFamily: 'ui-monospace, SFMono-Regular, Consolas, monospace', fontSize: 11, opacity: 0.55 },
      button: {
        padding: '5px 12px', borderRadius: 7, border: `1px solid ${palette.border}`,
        background: 'transparent', color: 'inherit', cursor: 'pointer', fontSize: 13, lineHeight: '18px',
      },
      primary: { padding: '6px 14px', borderRadius: 7, border: '1px solid transparent', background: palette.accent, color: '#fff', cursor: 'pointer', fontSize: 13, fontWeight: 500 },
      dangerBtn: { padding: '4px 10px', borderRadius: 7, border: '1px solid transparent', background: 'transparent', color: palette.danger, cursor: 'pointer', fontSize: 12 },
      input: {
        padding: '7px 10px', borderRadius: 7, border: `1px solid ${palette.border}`,
        background: 'transparent', color: 'inherit', fontSize: 13, outline: 'none', flex: 1,
      },
      select: {
        padding: '7px 8px', borderRadius: 7, border: `1px solid ${palette.border}`,
        background: 'transparent', color: 'inherit', fontSize: 13, outline: 'none',
      },
      pill: (color) => ({
        fontSize: 11, padding: '2px 8px', borderRadius: 999, color,
        background: `${color}1f`, border: `1px solid ${color}33`, whiteSpace: 'nowrap',
      }),
      empty: { padding: '18px 12px', textAlign: 'center', fontSize: 12, opacity: 0.5 },
      error: { fontSize: 12, color: palette.danger, padding: '6px 2px' },
    }

    // ---------------------------------------------------------------- 图标
    function BookIcon({ size = 16 }) {
      return h('svg', {
        width: size, height: size, viewBox: '0 0 24 24', fill: 'none',
        stroke: 'currentColor', strokeWidth: 1.6, strokeLinecap: 'round', strokeLinejoin: 'round',
        'aria-hidden': true,
      },
        h('path', { d: 'M4 5.5A2.5 2.5 0 0 1 6.5 3H19v15H6.5A2.5 2.5 0 0 0 4 20.5z' }),
        h('path', { d: 'M4 20.5A2.5 2.5 0 0 1 6.5 18H19v3H6.5A2.5 2.5 0 0 1 4 20.5z' }),
      )
    }

    // ---------------------------------------------------------------- 管理面板
    function Manager({ compact }) {
      const [status, setStatus] = useState(null)
      const [bases, setBases] = useState([])
      const [activeBase, setActiveBase] = useState(null)
      const [docs, setDocs] = useState([])
      const [name, setName] = useState('')
      const [kbType, setKbType] = useState('document')
      const [dataDir, setDataDir] = useState('')
      const [busy, setBusy] = useState(false)
      const [error, setError] = useState('')
      const [tick, setTick] = useState(0)
      const timer = useRef(null)

      const refreshStatus = useCallback(async () => {
        try { setStatus(await api('/api/weknora/status')) }
        catch (e) { setStatus({ ok: false, error: e.message }) }
      }, [])
      const refreshBases = useCallback(async () => {
        try { setBases((await api('/api/weknora/bases')).bases || []) }
        catch (e) { setError(e.message) }
      }, [])
      const refreshDocs = useCallback(async (kb) => {
        if (!kb) { setDocs([]); return }
        try { setDocs((await api(`/api/weknora/docs?kb=${encodeURIComponent(kb)}`)).docs || []) }
        catch (e) { setError(e.message) }
      }, [])

      useEffect(() => { refreshStatus(); refreshBases() }, [refreshStatus, refreshBases])
      useEffect(() => { refreshDocs(activeBase) }, [activeBase, refreshDocs])
      useEffect(() => {
        if (status && status.initialized === false && !dataDir) setDataDir(status.suggested || '')
      }, [status, dataDir])

      // 自动刷新：有文档处于解析中时 2.5 秒轮询，否则 10 秒兜底刷新状态
      useEffect(() => {
        const anyBusy = docs.some(isBusyDoc)
        const interval = anyBusy ? 2500 : 10000
        timer.current = setInterval(() => {
          refreshStatus()
          if (activeBase) refreshDocs(activeBase)
          if (anyBusy) setTick((value) => value + 1)
        }, interval)
        return () => clearInterval(timer.current)
      }, [docs, activeBase, refreshStatus, refreshDocs, tick])

      const run = async (action) => {
        setBusy(true); setError('')
        try { await action() } catch (e) { setError(e.message) } finally { setBusy(false) }
      }

      const createBase = () => run(async () => {
        if (!name.trim()) return
        const created = await api('/api/weknora/bases', {
          method: 'POST', headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ name: name.trim(), type: kbType }),
        })
        setName('')
        await refreshBases()
        if (created?.id) setActiveBase(created.id)
      })

      const deleteBase = (base) => run(async () => {
        const ok = window.confirm(`删除知识库「${base.name || base.id}」及其中的文档？`)
        if (!ok) return
        await api(`/api/weknora/bases?id=${encodeURIComponent(base.id ?? base.kb_id)}`, { method: 'DELETE' })
        if (activeBase === (base.id ?? base.kb_id)) setActiveBase(null)
        await refreshBases()
      })

      const upload = (file) => run(async () => {
        if (!file || !activeBase) return
        await api(`/api/weknora/upload?kb=${encodeURIComponent(activeBase)}&name=${encodeURIComponent(file.name)}`, {
          method: 'POST', body: file,
        })
        await refreshDocs(activeBase)
      })

      const deleteDoc = (doc) => run(async () => {
        await api(`/api/weknora/docs?kb=${encodeURIComponent(activeBase)}&id=${encodeURIComponent(doc.id)}`, { method: 'DELETE' })
        await refreshDocs(activeBase)
      })

      const reparseDoc = (doc) => run(async () => {
        await api(`/api/weknora/reparse?kb=${encodeURIComponent(activeBase)}&id=${encodeURIComponent(doc.id)}`, { method: 'POST' })
        await refreshDocs(activeBase)
      })

      const activeBaseInfo = bases.find((base) => (base.id ?? base.kb_id) === activeBase)
      const activeBaseType = activeBaseInfo?.type

      const pickFolder = () => run(async () => {
        const result = await api('/api/weknora/pick-folder', { method: 'POST' })
        if (result && result.path) setDataDir(result.path)
      })

      const startUsing = () => run(async () => {
        await api('/api/weknora/init', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ dataDir }),
        })
        await refreshStatus()
        await refreshBases()
      })

      const statusPill = status === null
        ? h('span', { style: s.pill('#8a8a8a') }, '检查中')
        : status.ok
          ? h('span', { style: s.pill(palette.ok) }, `运行中 · :${status.port}`)
          : h('span', { style: s.pill(palette.danger) }, '未运行')
      const docreaderPill = status && status.ok
        ? h('span', { style: s.pill(status.docreader ? palette.ok : '#b8860b') },
          status.docreader ? '解析服务就绪'
            : status.docreaderStarting ? '解析服务启动中…' : '解析服务未启动')
        : null

      const activeDocsBusy = docs.some(isBusyDoc)

      // 首次使用：先选定数据存放位置，再建实例
      if (status && status.initialized === false) {
        return h('div', { style: s.root },
          h('div', { style: s.header },
            h('h2', { style: s.title }, 'WeKnora 知识库'),
            h('span', { style: s.pill('#b8860b') }, '首次使用'),
          ),
          h('div', { style: s.card },
            h('h3', { style: s.cardTitle }, '选择知识库数据存放的位置'),
            h('div', { style: s.sub },
              '知识库文件会保存在这个目录。建议放在本机非系统盘；不要选网络盘或 U 盘（SQLite 会锁坏）。'),
            h('div', { style: s.row },
              h('input', {
                style: s.input, value: dataDir, placeholder: '例如 D:\\WeKnoraData',
                disabled: busy,
                onChange: (e) => setDataDir(e.target.value),
              }),
              h('button', { style: s.button, disabled: busy, onClick: pickFolder }, '浏览…'),
            ),
            h('div', { style: s.row },
              h('span', { style: s.sub }, '确定后会建库实例并绑定本机模型，约十几秒。'),
              h('span', { style: s.spacer }),
              h('button', {
                style: s.primary, disabled: busy || !dataDir.trim(), onClick: startUsing,
              }, busy ? '初始化中…' : '确定并开始使用'),
            ),
            h('div', { style: s.sub },
              '默认位置：', h('span', { style: s.mono }, status.suggested || ''),
              '（不想选可直接用默认）'),
            error ? h('div', { style: s.error }, error) : null,
          ),
        )
      }

      return h('div', { style: s.root },
        h('div', { style: s.header },
          h('h2', { style: s.title }, 'WeKnora 知识库'),
          statusPill,
          docreaderPill,
          h('span', { style: s.spacer }),
          h('button', { style: s.button, disabled: busy, onClick: () => { refreshStatus(); refreshBases(); if (activeBase) refreshDocs(activeBase) } }, '刷新'),
        ),
        status && !status.ok && status.error ? h('div', { style: s.error }, status.error) : null,
        error ? h('div', { style: s.error }, error) : null,

        h('div', { style: s.card },
          h('div', { style: s.row },
            h('input', {
              style: s.input, placeholder: '新建知识库，输入名称后回车', value: name,
              onChange: (e) => setName(e.target.value),
              onKeyDown: (e) => { if (e.key === 'Enter') createBase() },
            }),
            h('select', {
              style: s.select, value: kbType, disabled: busy,
              title: '知识库类型',
              onChange: (e) => setKbType(e.target.value),
            },
              KB_TYPE_OPTIONS.map((option) =>
                h('option', { key: option.value, value: option.value }, option.label)),
            ),
            h('button', { style: s.primary, disabled: busy || !name.trim(), onClick: createBase }, '创建'),
          ),
        ),

        h('div', { style: s.card },
          h('div', { style: s.row },
            h('h3', { style: s.cardTitle }, '知识库'),
            h('span', { style: s.sub }, `${bases.length} 个`),
            h('span', { style: s.spacer }),
            activeDocsBusy ? h('span', { style: s.pill('#b8860b') }, '解析中…') : null,
          ),
          bases.length === 0
            ? h('div', { style: s.empty }, '还没有知识库，先在上面创建一个')
            : bases.map((base) => {
              const id = base.id ?? base.kb_id
              const isActive = id === activeBase
              const docsCount = base.knowledge_count ?? base.doc_count
              return h('div', {
                key: id,
                style: {
                  ...s.listItem,
                  background: isActive ? 'rgba(47,122,214,0.10)' : 'transparent',
                  borderColor: isActive ? 'rgba(47,122,214,0.35)' : 'transparent',
                },
              },
                h('button', {
                  style: { ...s.button, border: 'none', background: 'transparent', padding: 0, fontSize: 14 },
                  onClick: () => setActiveBase(isActive ? null : id),
                  title: isActive ? '收起文档' : '查看文档',
                }, `${isActive ? '▾' : '▸'} ${base.name || base.title || '(未命名)'}`),
                base.type ? h('span', { style: s.pill('#2f7ad6') }, kbTypeLabel(base.type)) : null,
                h('span', { style: s.mono }, id),
                h('span', { style: s.spacer }),
                docsCount !== undefined ? h('span', { style: s.sub }, `${docsCount} 篇`) : null,
                h('button', { style: s.dangerBtn, disabled: busy, onClick: () => deleteBase(base) }, '删除'),
              )
            }),
        ),

        activeBase ? h('div', { style: s.card },
          h('div', { style: s.row },
            h('h3', { style: s.cardTitle }, '文档'),
            h('span', { style: s.sub }, `${docs.length} 篇`),
            h('span', { style: s.spacer }),
            activeBaseType === 'faq'
              ? h('span', { style: s.sub }, 'FAQ 库不接受文件上传，条目请用 knowledge_faq_add 添加')
              : h('label', { style: { ...s.button, cursor: 'pointer' } },
                '上传文档',
                h('input', {
                  type: 'file', style: { display: 'none' }, disabled: busy,
                  onChange: (e) => { const file = e.target.files && e.target.files[0]; if (file) upload(file); e.target.value = '' },
                }),
              ),
          ),
          docs.length === 0
            ? h('div', { style: s.empty }, '还没有文档，点右上角"上传文档"')
            : h('div', { style: { display: 'flex', flexDirection: 'column', gap: 2 } },
              docs.map((doc) => {
                const statusText = statusOf(doc) || 'unknown'
                const color = /completed/i.test(statusText) ? palette.ok
                  : /failed|error/i.test(statusText) ? palette.danger : '#b8860b'
                return h('div', { key: doc.id, style: s.listItem },
                  h('span', { style: { flex: 1, fontSize: 13, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' } },
                    doc.title || doc.file_name || doc.name || doc.id),
                  /processing|pending|finalizing/i.test(statusText)
                    ? h('span', { style: s.pill(color) }, `${statusText}…`)
                    : h('span', { style: s.pill(color) }, statusText),
                  h('button', { style: { ...s.dangerBtn, color: 'inherit' }, disabled: busy, onClick: () => reparseDoc(doc) }, '重新解析'),
                  h('button', { style: s.dangerBtn, disabled: busy, onClick: () => deleteDoc(doc) }, '删除'),
                )
              }),
            ),
        ) : null,
      )
    }

    // ---------------------------------------------------------------- 侧边栏图标 + 浮层
    function SidebarEntry() {
      // 点击由外壳处理：它按条目 id 选中央面板（main 插槽的 key）
      return h('div', {
        'data-wk-icon': 'weknora',
        role: 'button',
        tabIndex: 0,
        title: 'WeKnora 知识库',
        'aria-label': 'WeKnora 知识库',
        style: {
          width: 18, height: 18, display: 'flex', alignItems: 'center', justifyContent: 'center',
          borderRadius: 8, border: 'none', background: 'transparent',
          color: 'inherit', cursor: 'pointer', padding: 0,
          outline: 'none', userSelect: 'none',
        },
      }, h(BookIcon, { size: 16 }))
    }

    // ---------------------------------------------------------------- 中央面板页面
    function MainPage() {
      return h('div', {
        style: { height: '100%', overflow: 'auto', boxSizing: 'border-box', padding: '22px 28px 40px' },
      },
        h('div', { style: { maxWidth: 880, margin: '0 auto' } }, h(Manager, { compact: false })),
      )
    }

    // ---------------------------------------------------------------- 注册
    function SectionView() {
      return h(Manager, { compact: false })
    }

    return {
      inject: ['slots'],
      apply(ctx) {
        // 左侧导航栏图标
        ctx.slots.inject('sidebar.panellist', () => ctx.slots.register({
          name: 'sidebar.panellist', id: 'weknora', order: 80, label: '知识库',
        }, SidebarEntry))

        // 中央区域页面：key 与侧边栏条目 id 一致，外壳选中该条目时渲染
        ctx.slots.inject('main', () => ctx.slots.register({
          name: 'main', key: 'weknora',
        }, MainPage))

        // 设置页里的常驻分区
        ctx.slots.inject('settings.section', () => ctx.slots.register({
          name: 'settings.section', id: 'weknora', order: 60, label: 'WeKnora',
        }, SectionView))
      },
    }
  },
})
