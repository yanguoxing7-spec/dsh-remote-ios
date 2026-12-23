/**
 * @local/dsh-phone-remote — 手机遥控
 *
 * 在局域网起一个 HTTP + SSE 服务，把手机聊天框接到 DSH：手机发来的每一条
 * 消息都会作为一条用户消息进入一个专用 DSH 会话（默认预设，含模型 + CUA
 * 全套工具），由 agent 循环解释并真正操作这台电脑的鼠标键盘，结果通过 SSE
 * 实时推回手机。
 */
import { createServer } from 'node:http'
import { execFile as execFileCb, spawn } from 'node:child_process'
import { createInterface } from 'node:readline'
import { promisify } from 'node:util'
import { randomInt, randomUUID } from 'node:crypto'
import { hostname, networkInterfaces, tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { mkdir, readFile, writeFile } from 'node:fs/promises'
import { InputController, normalizeInput } from './input.js'

/** Stable Cordis plugin name. */
export const name = 'phone-remote'

/** Core services required to create the phone agent and mount a preset. */
export const inject = ['agents', 'agentPresets']

/** 配置默认值。不再依赖 schemastery，避免本地目录安装时缺包导致激活失败。 */
const DEFAULTS = {
  host: '0.0.0.0',
  port: 8787,
  secret: '',
  consent: 'ask',
  answerTimeoutMs: 120000,
  screenCapture: true,
  screenFps: 3,
  inputControl: true,
}

/** 把 row 的原始 config 归一化成带默认值的对象。 */
function normalizeConfig(raw) {
  const port = Number(raw?.port)
  const fps = Number(raw?.screenFps)
  const answer = Number(raw?.answerTimeoutMs)
  return {
    host: typeof raw?.host === 'string' && raw.host ? raw.host : DEFAULTS.host,
    port: Number.isInteger(port) && port >= 1 && port <= 65535 ? port : DEFAULTS.port,
    secret: typeof raw?.secret === 'string' ? raw.secret : DEFAULTS.secret,
    consent: raw?.consent === 'allow' ? 'allow' : DEFAULTS.consent,
    preset: typeof raw?.preset === 'string' && raw.preset ? raw.preset : undefined,
    workspace: typeof raw?.workspace === 'string' && raw.workspace ? raw.workspace : undefined,
    answerTimeoutMs: Number.isFinite(answer) && answer >= 1000 ? answer : DEFAULTS.answerTimeoutMs,
    screenCapture: raw?.screenCapture !== false,
    screenFps: Number.isFinite(fps) && fps >= 1 && fps <= 15 ? fps : DEFAULTS.screenFps,
    inputControl: raw?.inputControl !== false,
  }
}

/** 服务根目录，用于读取 page.html。 */
const ROOT = dirname(fileURLToPath(import.meta.url))

/** 提取消息文本内容（等价 dsh-llm 的 extractTextContent，本地实现避免额外依赖）。 */
function extractText(content) {
  let out = ''
  for (const block of content ?? []) {
    if (block && block.type === 'text' && typeof block.text === 'string') {
      if (out) out += '\n'
      out += block.text
    }
  }
  return out
}

/** 构造一条用户消息（等价 createUserMessage({ source: { kind: 'user' } })）。 */
function userMessage(text) {
  return {
    id: randomUUID(),
    role: 'user',
    content: [{ type: 'text', text }],
    source: { kind: 'user' },
  }
}

/** 构造内容块任意的用户消息（文本 + 图片块）。 */
function userMessageBlocks(blocks) {
  return { id: randomUUID(), role: 'user', content: blocks, source: { kind: 'user' } }
}

/** 按 mediaType 取扩展名，用于落盘文件名。 */
function extFor(mediaType) {
  const m = String(mediaType ?? '').toLowerCase()
  if (m.includes('jpeg') || m.includes('jpg')) return 'jpg'
  if (m.includes('png')) return 'png'
  if (m.includes('webp')) return 'webp'
  if (m.includes('gif')) return 'gif'
  if (m.includes('mp4')) return 'mp4'
  if (m.includes('quicktime') || m.includes('mov')) return 'mov'
  return 'bin'
}

/**
 * 把授权请求里每个问题映射成手机能渲染的轻量结构。
 */
function projectQuestions(questions) {
  return questions.map((question) => ({
    id: question.id,
    question: question.question,
    detail: question.detail,
    multiSelect: question.multiSelect === true,
    options: (question.options ?? []).map((option) => ({
      label: option.label,
      description: option.description,
    })),
  }))
}

/**
 * 把一条 session 事件投影成手机可渲染的帧；返回 undefined 表示不需要推送。
 */
function projectEvent(event, toolNames) {
  switch (event.type) {
    case 'turn/start':
      return { type: 'turn_start', turn: event.data.turn }
    case 'turn/end':
      return { type: 'turn_end', turn: event.data.turn, reason: event.data.reason?.kind }
    case 'user/message':
      return { type: 'user', id: event.data.id, text: extractText(event.data.content ?? []) }
    case 'assistant/message':
      return { type: 'assistant', id: event.data.message.id, text: extractText(event.data.message.content) }
    case 'tool/call':
      toolNames.set(event.data.callId, event.data.name)
      return { type: 'tool_start', name: event.data.name }
    case 'tool/result': {
      const callId = event.data.message?.toolCallId
      const toolName = callId === undefined ? '' : toolNames.get(callId) ?? ''
      return {
        type: 'tool_end',
        name: toolName,
        error: event.data.error
          ? { name: event.data.error.name, code: event.data.error.code }
          : undefined,
      }
    }
    default:
      return undefined
  }
}

/** 授权请求的自动同意：仅当全部问题都是 approval 意图时才给结果。 */
function approveAll(questions) {
  const answers = []
  for (const question of questions) {
    if (question.intent?.kind !== 'approval') return undefined
    answers.push({ id: question.id, selected: [question.intent.approve] })
  }
  return { answers }
}

/**
 * 把一个用户文本消息送入手机会话。agent.followup 会作为下一条用户消息
 * 唤醒 agent 循环，模型随即用 CUA 工具驱动鼠标键盘。
 */
function submitText(agent, text) {
  agent.followup(userMessage(text))
}

/**
 * Host 插件入口：启动 HTTP+SSE 服务，惰性创建手机会话，转发授权。
 */
export function apply(ctx, rawConfig) {
  const config = normalizeConfig(rawConfig)
  // P1：未配置令牌时自动生成一个，非本机访问必须带 ?token=。
  if (!config.secret) {
    config.secret = randomUUID()
    ctx.logger.warn('phone-remote: 未配置 secret，已自动生成随机令牌（下方地址已带 ?token=）')
  }
  // 6 位配对码：扫不了二维码时的备选，也可直接作为授权凭证（?code=）。
  const pairingCode = String(randomInt(100000, 1000000))
  let agent = undefined
  let agentHandle = undefined
  let creating = undefined
  let stopSessionListener = undefined
  const clients = new Set()
  const pendingAsks = new Map()
  const toolNames = new Map()
  const mjpegClients = new Set()
  let capProcess = undefined
  let capRl = undefined
  let latestFrame = undefined
  let capScriptPath = undefined
  let capTimer = undefined
  let capInit = undefined
  const input = new InputController({ enabled: config.inputControl })

  const resolveCwd = async () => {
    if (config.workspace) return config.workspace
    const fs = ctx.get('fs')
    if (fs !== undefined) {
      try { return fs.processPath(await fs.resolve('.')) } catch { /* fall through */ }
    }
    return process.cwd()
  }

  /** 落盘 + 图片/视频帧交给模型，再唤醒会话。 */
  const admitAndSend = async (agent, kind, text, files) => {
    const cwd = await resolveCwd()
    const dir = join(cwd, 'phone-remote-uploads')
    await mkdir(dir, { recursive: true })
    const stamp = Date.now()
    const saved = []
    for (let i = 0; i < files.length; i++) {
      const f = files[i]
      const name = `${stamp}-${String(i).padStart(2, '0')}.${extFor(f.mediaType)}`
      const path = join(dir, name)
      await writeFile(path, Buffer.from(f.data, 'base64'))
      saved.push({ name, path, mediaType: f.mediaType })
    }

    const attachments = ctx.get('attachments')
    const imageFiles = files.filter((f) => typeof f.mediaType === 'string' && f.mediaType.startsWith('image/'))
    const maxImages = attachments?.imageLimits?.maxImagesPerMessage ?? 20
    const toAdmit = imageFiles.slice(0, Math.min(maxImages, imageFiles.length))
    let refs = []
    if (attachments !== undefined && toAdmit.length > 0) {
      refs = await attachments.saveImages(toAdmit.map((f) => ({
        data: Buffer.from(f.data, 'base64'), mediaType: f.mediaType, name: f.name || undefined,
      })))
    }

    const blocks = []
    const label = kind === 'video'
      ? `用户发来一段视频，已抽帧 ${imageFiles.length} 帧（${refs.length} 帧给模型，全部已存 ${dir}）。`
      : `用户发来一张图片，已存 ${dir}。`
    blocks.push({ type: 'text', text: text ? `${text}\n${label}` : label })
    for (const ref of refs) blocks.push({ type: 'image', attachment: ref })

    agent.followup(userMessageBlocks(blocks))
    return { ok: true, kind, savedCount: saved.length, images: refs.length, dir }
  }

  const safeSend = (res, frame) => {
    try { res.write(`data: ${JSON.stringify(frame)}\n\n`) } catch { /* client gone */ }
  }

  const broadcast = (frame) => {
    for (const res of clients) safeSend(res, frame)
  }

  /** MJPEG 直播：起一个常驻 PowerShell 进程持续抓屏，逐帧 base64 输出。 */
  const mjpegScript = () => {
    const sleepMs = Math.round(1000 / Math.max(1, config.screenFps ?? 3))
    const max = 1280
    return [
      'Add-Type -AssemblyName System.Drawing',
      'Add-Type -AssemblyName System.Windows.Forms',
      'Add-Type -TypeDefinition \'using System.Runtime.InteropServices; public class DshCaptureDpi { [DllImport("user32.dll")] public static extern bool SetProcessDPIAware(); }\'',
      '[DshCaptureDpi]::SetProcessDPIAware() | Out-Null',
      `$sleepMs = ${sleepMs}`,
      `$max = ${max}`,
      'while ($true) {',
      '  try {',
      '    $b = [System.Windows.Forms.SystemInformation]::VirtualScreen',
      '    $src = New-Object System.Drawing.Bitmap $b.Width, $b.Height',
      '    $g = [System.Drawing.Graphics]::FromImage($src)',
      '    $g.CopyFromScreen($b.Left, $b.Top, 0, 0, $b.Size)',
      '    $g.Dispose()',
      '    $img = $src',
      '    if ($src.Width -gt $max) {',
      '      $scale = $max / $src.Width',
      '      $w = [int]($src.Width * $scale)',
      '      $h = [int]($src.Height * $scale)',
      '      $img = New-Object System.Drawing.Bitmap $src, $w, $h',
      '    }',
      '    $ms = New-Object System.IO.MemoryStream',
      '    $img.Save($ms, [System.Drawing.Imaging.ImageFormat]::Jpeg)',
      '    $bytes = $ms.ToArray()',
      '    $ms.Dispose()',
      '    $img.Dispose()',
      '    if (-not [object]::ReferenceEquals($img, $src)) { $src.Dispose() }',
      '    [Console]::Out.WriteLine([Convert]::ToBase64String($bytes))',
      '    [Console]::Out.Flush()',
      "    Start-Sleep -Milliseconds $sleepMs",
      '  } catch {',
      '    Start-Sleep -Milliseconds 500',
      '  }',
      '}',
    ].join('\n')
  }

  const writeMjpegFrame = (res, buf) => {
    try {
      const header = Buffer.from(`--frame\r\nContent-Type: image/jpeg\r\nContent-Length: ${buf.length}\r\n\r\n`)
      const chunk = Buffer.concat([header, buf, Buffer.from('\r\n')])
      // P2-2：写不动（背压）时标记并跳帧，等 drain 再恢复，避免慢客户端无限堆积。
      if (res.write(chunk) === false) res.__mjpegBack = true
    } catch { /* client gone */ }
  }

  // P2：抓屏初始化串行化——用 promise 锁，后来的调用等第一个完成，避免重复 spawn。
  const ensureMjpegCapture = () => {
    if (capProcess !== undefined && capProcess.exitCode === null) return Promise.resolve()
    if (capInit !== undefined) return capInit
    capInit = (async () => {
      capScriptPath ??= join(tmpdir(), 'phone-remote-mjpeg.ps1')
      await writeFile(capScriptPath, mjpegScript(), 'utf8')
      const child = spawn('powershell.exe', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', capScriptPath], {
        stdio: ['ignore', 'pipe', 'ignore'],
        windowsHide: true,
      })
      capProcess = child
      capRl = createInterface({ input: child.stdout })
      capRl.on('line', (line) => {
        if (!line) return
        try {
          const buf = Buffer.from(line, 'base64')
          latestFrame = buf
          for (const res of mjpegClients) {
            if (res.__mjpegBack === true) continue
            writeMjpegFrame(res, buf)
          }
        } catch { /* ignore malformed frame */ }
      })
      child.on('exit', () => { capProcess = undefined; capRl = undefined; latestFrame = undefined })
      child.on('error', () => { capProcess = undefined; capRl = undefined; latestFrame = undefined })
    })().finally(() => { capInit = undefined })
    return capInit
  }

  const scheduleMjpegStop = () => {
    if (mjpegClients.size > 0) return
    clearTimeout(capTimer)
    capTimer = setTimeout(() => {
      if (mjpegClients.size === 0 && capProcess !== undefined) {
        try { capProcess.kill() } catch { /* ignore */ }
        capProcess = undefined
        capRl = undefined
        latestFrame = undefined
      }
    }, 5000)
  }

  /** 惰性创建专用手机 agent（默认预设 + 模型 + CUA 全套工具）。 */
  const getAgent = () => {
    if (agent !== undefined) return Promise.resolve(agent)
    if (creating === undefined) {
      creating = (async () => {
        const { id: presetId } = config.preset !== undefined
          ? { id: config.preset }
          : await ctx.agentPresets.resolve()
        const cwd = await resolveCwd()
        const handle = await ctx.agents.create({
          sessionId: `phone-remote-${randomUUID()}`,
          meta: { cwd, agentPreset: presetId },
          setup: async (agentCtx) => { await ctx.agentPresets.mount(agentCtx, presetId) },
        })
        agentHandle = handle
        agent = handle.agent
        await agent.whenIdle()
        attachConsent()
        // 只监听这个 agent 自己的事件，然后广播给所有手机客户端。
        stopSessionListener = agent.ctx.on('session/event', (session, event) => {
          if (session !== agent.session) return
          const frame = projectEvent(event, toolNames)
          if (frame !== undefined) broadcast(frame)
        })
        return agent
      })().finally(() => { creating = undefined })
    }
    return creating
  }

  /** 向手机（或超时后回退到电脑端）请求一次授权。 */
  const askPhone = (request, next) => {
    if (clients.size === 0) return next()
    const qid = randomUUID()
    const questions = request.questions
    const pending = new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        pendingAsks.delete(qid)
        // 手机没在时限内作答，回退到电脑端已有答案器。
        next().then(resolve, reject)
      }, config.answerTimeoutMs)
      pendingAsks.set(qid, { resolve, reject, timer, questions })
    })
    broadcast({ type: 'ask', qid, questions: projectQuestions(questions) })
    return pending
  }

  /** 手机回传的授权答案。 */
  const answerAsk = (qid, selectedMap) => {
    const pending = pendingAsks.get(qid)
    if (pending === undefined) return false
    const answers = []
    for (const question of pending.questions) {
      const selected = selectedMap[question.id]
      if (!Array.isArray(selected) || selected.length === 0) return false
      const labels = new Set((question.options ?? []).map((option) => option.label))
      if (!selected.every((label) => labels.has(label))) return false
      answers.push({ id: question.id, selected })
    }
    clearTimeout(pending.timer)
    pendingAsks.delete(qid)
    pending.resolve({ answers })
    return true
  }

  const authorized = (req) => {
    if (!config.secret) return false
    const url = new URL(req.url, 'http://localhost')
    if (url.searchParams.get('token') === config.secret) return true
    if (url.searchParams.get('code') === pairingCode) return true
    return req.headers.authorization === `Bearer ${config.secret}`
  }

  const readJson = async (req) => {
    let raw = ''
    let total = 0
    for await (const chunk of req) {
      total += chunk.length
      if (total > 120 * 1024 * 1024) return undefined
      raw += chunk
    }
    if (!raw) return undefined
    try {
      const value = JSON.parse(raw)
      if (value !== null && typeof value === 'object' && !Array.isArray(value)) return value
      return undefined
    } catch {
      return undefined
    }
  }

  const sendJson = (res, status, value) => {
    res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8' })
    res.end(JSON.stringify(value))
  }

  const route = async (req, res) => {
    const url = new URL(req.url, 'http://localhost')
    const path = url.pathname

    if (path === '/') {
      if (!authorized(req)) { sendJson(res, 401, { ok: false, error: 'unauthorized' }); return }
      const html = await readFile(join(ROOT, 'page.html'), 'utf8')
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' })
      res.end(html)
      return
    }

    if (path === '/health') {
      sendJson(res, 200, {
        ok: true,
        hostname: hostname(),
        agent: agent === undefined ? 'starting' : 'ready',
        clients: clients.size,
        consent: config.consent,
        screenCapture: config.screenCapture !== false,
        inputControl: config.inputControl,
        input: input.supported,
      })
      return
    }

    if (path === '/files') {
      if (!authorized(req)) { sendJson(res, 401, { ok: false, error: 'unauthorized' }); return }
      try {
        const cwd = await resolveCwd()
        const dir = join(cwd, 'phone-remote-uploads')
        const { readdir, stat } = await import('node:fs/promises')
        let list = []
        try {
          const names = await readdir(dir)
          const rows = await Promise.all(names.map(async (name) => {
            const s = await stat(join(dir, name)).catch(() => null)
            return { name, size: s?.size ?? 0, mtimeMs: s?.mtimeMs ?? 0 }
          }))
          list = rows.sort((a, b) => b.mtimeMs - a.mtimeMs)
        } catch { /* 目录不存在 */ }
        sendJson(res, 200, { ok: true, dir, files: list })
      } catch (error) {
        sendJson(res, 500, { ok: false, error: error instanceof Error ? error.message : String(error) })
      }
      return
    }

    if (path === '/screen') {
      if (!authorized(req)) { sendJson(res, 401, { ok: false, error: 'unauthorized' }); return }
      if (config.screenCapture === false) { sendJson(res, 404, { ok: false, error: 'screenCapture disabled' }); return }
      try {
        const data = await captureScreen()
        res.writeHead(200, { 'Content-Type': 'image/jpeg', 'Cache-Control': 'no-store' })
        res.end(data)
      } catch (error) {
        sendJson(res, 500, { ok: false, error: error instanceof Error ? error.message : String(error) })
      }
      return
    }

    if (path === '/stream.mjpeg') {
      if (!authorized(req)) { sendJson(res, 401, { ok: false, error: 'unauthorized' }); return }
      if (config.screenCapture === false) { sendJson(res, 404, { ok: false, error: 'screenCapture disabled' }); return }
      res.writeHead(200, {
        'Content-Type': 'multipart/x-mixed-replace; boundary=frame',
        'Cache-Control': 'no-cache, no-store, must-revalidate',
        'Pragma': 'no-cache',
        'Connection': 'keep-alive',
      })
      mjpegClients.add(res)
      res.on('drain', () => { res.__mjpegBack = false })
      req.on('close', () => { mjpegClients.delete(res); scheduleMjpegStop() })
      try {
        await ensureMjpegCapture()
        if (latestFrame !== undefined) writeMjpegFrame(res, latestFrame)
      } catch (error) {
        try { res.end() } catch { /* ignore */ }
        mjpegClients.delete(res)
      }
      return
    }

    if (path === '/manifest.json') {
      try {
        const data = await readFile(join(ROOT, 'manifest.json'), 'utf8')
        res.writeHead(200, { 'Content-Type': 'application/manifest+json; charset=utf-8' })
        res.end(data)
      } catch (error) {
        sendJson(res, 500, { ok: false, error: error instanceof Error ? error.message : String(error) })
      }
      return
    }

    if (path === '/icon.svg') {
      try {
        const data = await readFile(join(ROOT, 'icon.svg'))
        res.writeHead(200, { 'Content-Type': 'image/svg+xml', 'Cache-Control': 'public, max-age=86400' })
        res.end(data)
      } catch (error) {
        sendJson(res, 500, { ok: false, error: error instanceof Error ? error.message : String(error) })
      }
      return
    }

    if (path === '/pair') {
      try {
        const html = pairPage(lanHost(), config.port, config.secret, pairingCode)
        res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' })
        res.end(html)
      } catch (error) {
        sendJson(res, 500, { ok: false, error: error instanceof Error ? error.message : String(error) })
      }
      return
    }

    if (path === '/stream') {
      if (!authorized(req)) { sendJson(res, 401, { ok: false, error: 'unauthorized' }); return }
      res.writeHead(200, {
        'Content-Type': 'text/event-stream',
        'Cache-Control': 'no-cache',
        'Connection': 'keep-alive',
      })
      res.write('retry: 3000\n\n')
      clients.add(res)
      req.on('close', () => { clients.delete(res) })
      // P2-3：新连接重发尚未回答的授权请求（保留原 qid），手机刷新后卡片不丢。
      for (const [qid, pending] of pendingAsks) {
        safeSend(res, { type: 'ask', qid, questions: projectQuestions(pending.questions) })
      }
      try {
        await getAgent()
        const messages = agent.session.deriveMessages()
        for (const message of messages) {
          if (message.role === 'user') safeSend(res, { type: 'user', id: message.id, text: extractText(message.content) })
          else if (message.role === 'assistant') safeSend(res, { type: 'assistant', id: message.id, text: extractText(message.content) })
        }
        safeSend(res, { type: 'ready' })
      } catch (error) {
        safeSend(res, { type: 'error', text: error instanceof Error ? error.message : String(error) })
      }
      return
    }

    if (path === '/message' && req.method === 'POST') {
      if (!authorized(req)) { sendJson(res, 401, { ok: false, error: 'unauthorized' }); return }
      const body = await readJson(req)
      if (body === undefined) { sendJson(res, 400, { ok: false, error: 'invalid json body' }); return }
      const text = typeof body.text === 'string' ? body.text.trim() : ''
      if (!text) { sendJson(res, 400, { ok: false, error: 'empty text' }); return }
      try {
        await getAgent()
        submitText(agent, text)
        sendJson(res, 200, { ok: true })
      } catch (error) {
        sendJson(res, 500, { ok: false, error: error instanceof Error ? error.message : String(error) })
      }
      return
    }

    if (path === '/answer' && req.method === 'POST') {
      if (!authorized(req)) { sendJson(res, 401, { ok: false, error: 'unauthorized' }); return }
      const body = await readJson(req)
      if (body === undefined) { sendJson(res, 400, { ok: false, error: 'invalid json body' }); return }
      const qid = typeof body.qid === 'string' ? body.qid : ''
      const answers = body.answers && typeof body.answers === 'object' && !Array.isArray(body.answers) ? body.answers : {}
      sendJson(res, 200, { ok: answerAsk(qid, answers) })
      return
    }

    // Direct remote mouse / keyboard for the native iOS screen console.
    if (path === '/input' && req.method === 'POST') {
      if (!authorized(req)) { sendJson(res, 401, { ok: false, error: 'unauthorized' }); return }
      if (!config.inputControl) { sendJson(res, 403, { ok: false, error: 'input_disabled' }); return }
      if (!input.supported) { sendJson(res, 501, { ok: false, error: 'input_supported_only_on_windows_desktop' }); return }
      const body = await readJson(req)
      if (body === undefined) { sendJson(res, 400, { ok: false, error: 'invalid json body' }); return }
      const checked = normalizeInput(body)
      if (!checked.ok) { sendJson(res, 400, { ok: false, error: checked.error }); return }
      try {
        const result = await input.send(checked.event)
        sendJson(res, result.ok ? 200 : 502, result)
      } catch (error) {
        sendJson(res, 502, { ok: false, error: error instanceof Error ? error.message : String(error) })
      }
      return
    }

    if (path === '/upload' && req.method === 'POST') {
      if (!authorized(req)) { sendJson(res, 401, { ok: false, error: 'unauthorized' }); return }
      const body = await readJson(req)
      if (body === undefined) { sendJson(res, 400, { ok: false, error: 'invalid json body' }); return }
      const kind = body.kind === 'video' ? 'video' : 'image'
      const text = typeof body.text === 'string' ? body.text.trim() : ''
      const files = Array.isArray(body.files)
        ? body.files.filter((f) => f && typeof f.data === 'string' && f.data.length > 0)
        : []
      if (files.length === 0) { sendJson(res, 400, { ok: false, error: 'no files' }); return }
      try {
        const a = await getAgent()
        sendJson(res, 200, await admitAndSend(a, kind, text, files))
      } catch (error) {
        sendJson(res, 500, { ok: false, error: error instanceof Error ? error.message : String(error) })
      }
      return
    }

    sendJson(res, 404, { ok: false, error: 'not found' })
  }

  // P2-1：HTTP 边界统一兜底，任何 handler 异常都不让宿主进程崩溃。
  const handle = (req, res) => {
    route(req, res).catch((error) => {
      if (res.headersSent) { try { res.end() } catch { /* ignore */ } ; return }
      sendJson(res, 500, { ok: false, error: error instanceof Error ? error.message : String(error) })
    })
  }

  // 授权答案器挂在 agent 自己的 scope 上，比电脑端答案器更靠前，
  // 因此手机会话的授权请求优先推送到手机。
  let stopConsent
  const attachConsent = () => {
    if (agent === undefined || stopConsent !== undefined) return
    stopConsent = agent.ctx.on('user-questions/request', (request, next) => {
      if (config.consent === 'allow') {
        const answer = approveAll(request.questions)
        if (answer !== undefined) return answer
        return next()
      }
      return askPhone(request, next)
    })
  }

  const server = createServer(handle)
  // P1：listen 的异步 error（端口被占 / host 绑不上）不能把宿主崩掉。
  server.on('error', (error) => {
    ctx.logger.error(`phone-remote: HTTP 服务启动失败（${error.message}）——请改 port/host 后重新启用该插件`)
  })
  server.listen(config.port, config.host, () => {
    const urls = lanUrls(config.port, config.secret)
    const host = lanHost()
    ctx.logger.info('phone-remote: ================== 配对信息 ==================')
    ctx.logger.info(`phone-remote:   配对码（6 位）：${pairingCode}`)
    ctx.logger.info(`phone-remote:   配对页（电脑上打开看二维码）：http://${host}:${config.port}/pair`)
    ctx.logger.info('phone-remote: ==================================================')
    ctx.logger.info('phone-remote: 手机打开下面任一地址即可遥控本机')
    for (const line of urls) ctx.logger.info(`phone-remote:   ${line}`)
  })

  ctx.effect(() => () => {
    input.dispose()
    stopConsent?.()
    stopSessionListener?.()
    for (const res of clients) { try { res.end() } catch { /* ignore */ } }
    clients.clear()
    for (const pending of pendingAsks.values()) clearTimeout(pending.timer)
    pendingAsks.clear()
    for (const res of mjpegClients) { try { res.end() } catch { /* ignore */ } }
    mjpegClients.clear()
    clearTimeout(capTimer)
    if (capProcess !== undefined) { try { capProcess.kill() } catch { /* ignore */ } }
    capProcess = undefined
    capRl = undefined
    latestFrame = undefined
    try { server.close() } catch { /* never started */ }
    void agentHandle?.dispose().catch(() => {})
  }, 'phone-remote: server')
}

/** 枚举局域网 IPv4 地址，生成手机可打开的 URL。 */
function lanUrls(port, secret) {
  const suffix = secret ? `?token=${encodeURIComponent(secret)}` : ''
  const found = []
  for (const infos of Object.values(networkInterfaces())) {
    for (const info of infos ?? []) {
      if (info.family !== 'IPv4' || info.internal) continue
      found.push(`http://${info.address}:${port}/${suffix}`)
    }
  }
  if (found.length === 0) found.push(`http://127.0.0.1:${port}/${suffix}`)
  return found
}

/** 取第一个非回环 IPv4 作为配对页 / 二维码用的主机地址。 */
function lanHost() {
  for (const infos of Object.values(networkInterfaces())) {
    for (const info of infos ?? []) {
      if (info.family === 'IPv4' && !info.internal) return info.address
    }
  }
  return '127.0.0.1'
}

/** 配对页：展示二维码（内含地址+令牌）+ 6 位配对码。二维码用 CDN 的 qrcode-generator 本地渲染。 */
function pairPage(host, port, token, code) {
  const pair = `dshremote://pair?h=${encodeURIComponent(host)}&p=${encodeURIComponent(String(port))}&t=${encodeURIComponent(token)}`
  const urlText = `http://${host}:${port}/pair`
  return `<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>DSH 手机遥控 · 配对</title>
<style>
  body { margin:0; background:#0f172a; color:#e2e8f0; font-family:-apple-system,"PingFang SC","Microsoft YaHei",sans-serif; display:flex; flex-direction:column; align-items:center; padding:32px 16px; }
  .card { background:#1e293b; border-radius:24px; padding:28px; text-align:center; max-width:440px; width:100%; box-shadow:0 10px 40px rgba(0,0,0,.45); }
  h1 { font-size:20px; margin:0 0 4px; }
  .sub { color:#94a3b8; font-size:13px; margin:0 0 20px; }
  #qr { background:#ffffff; display:inline-block; padding:12px; border-radius:12px; margin-bottom:16px; min-height:120px; min-width:120px; }
  .lbl { color:#94a3b8; font-size:12px; }
  .code { font-size:40px; font-weight:700; letter-spacing:8px; color:#38bdf8; margin:8px 0; font-variant-numeric:tabular-nums; }
  .url { color:#64748b; font-size:12px; word-break:break-all; margin-bottom:16px; }
  button { background:#38bdf8; color:#0f172a; border:none; border-radius:12px; padding:10px 18px; font-size:14px; font-weight:600; cursor:pointer; }
  .steps { text-align:left; color:#cbd5e1; font-size:13px; line-height:1.9; margin-top:20px; }
</style>
</head>
<body>
<div class="card">
  <h1>DSH 手机遥控 · 配对</h1>
  <p class="sub">iPhone 打开 App 扫这个二维码，即自动配对连接</p>
  <div id="qr">二维码加载中…</div>
  <div class="lbl">配对码（备用）</div>
  <div class="code">${code}</div>
  <div class="url">${urlText}</div>
  <button id="copy">复制配对码</button>
  <div class="steps">
    1. iPhone 打开「DSH 手机遥控」App<br>
    2. 点「扫码配对」，对准上方二维码<br>
    3. 扫不了？回 App 选「输配对码」，填电脑地址和上面 6 位数字
  </div>
</div>
<script src="https://cdn.jsdelivr.net/npm/qrcode-generator@1.4.4/qrcode.min.js"></script>
<script>
  var PAIR = ${JSON.stringify(pair)};
  document.getElementById('copy').onclick = function () {
    try { navigator.clipboard.writeText(${JSON.stringify(code)}); } catch (e) {}
  };
  function render() {
    try {
      var q = qrcode(0, 'M');
      q.addData(PAIR);
      q.make();
      document.getElementById('qr').innerHTML = q.createImgTag(6, 0);
    } catch (e) {
      document.getElementById('qr').textContent = '二维码加载失败，请用上面的配对码';
    }
  }
  render();
</script>
</body>
</html>`
}

const execFile = promisify(execFileCb)

/**
 * 用 PowerShell 的 CopyFromScreen 抓取整个虚拟桌面（多显示器合并），
 * 等比缩到 1600px 宽以内，写到临时 JPEG 后读回字节。
 */
async function captureScreen() {
  const outPath = join(tmpdir(), 'phone-remote-screen.jpg')
  const ps1Path = join(tmpdir(), 'phone-remote-screen.ps1')
  const out = JSON.stringify(outPath)
  const script = [
    'Add-Type -AssemblyName System.Drawing',
    'Add-Type -AssemblyName System.Windows.Forms',
    'Add-Type -TypeDefinition \'using System.Runtime.InteropServices; public class DshScreenDpi { [DllImport("user32.dll")] public static extern bool SetProcessDPIAware(); }\'',
    '[DshScreenDpi]::SetProcessDPIAware() | Out-Null',
    '$b = [System.Windows.Forms.SystemInformation]::VirtualScreen',
    '$src = New-Object System.Drawing.Bitmap $b.Width, $b.Height',
    '$g = [System.Drawing.Graphics]::FromImage($src)',
    '$g.CopyFromScreen($b.Left, $b.Top, 0, 0, $b.Size)',
    '$max = 1600',
    'if ($src.Width -gt $max) {',
    '  $scale = $max / $src.Width',
    '  $w = [int]($src.Width * $scale)',
    '  $h = [int]($src.Height * $scale)',
    '  $dst = New-Object System.Drawing.Bitmap $src, $w, $h',
    `  $dst.Save(${out}, [System.Drawing.Imaging.ImageFormat]::Jpeg)`,
    '  $dst.Dispose()',
    '} else {',
    `  $src.Save(${out}, [System.Drawing.Imaging.ImageFormat]::Jpeg)`,
    '}',
    '$g.Dispose()',
    '$src.Dispose()',
  ].join('\n')
  await writeFile(ps1Path, script, 'utf8')
  await execFile('powershell.exe', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', ps1Path], {
    windowsHide: true,
    timeout: 15000,
  })
  return readFile(outPath)
}
