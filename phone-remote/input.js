/**
 * Direct mouse / keyboard bridge for the DSH phone-remote plugin.
 *
 * Runs only on the Windows desktop that hosts DSH. Commands are validated here,
 * then executed sequentially by one long-lived PowerShell helper (input-helper.ps1)
 * so pointer movement does not pay a process-start cost for every event.
 */
import { spawn } from 'node:child_process'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { createInterface } from 'node:readline'

const ROOT = dirname(fileURLToPath(import.meta.url))
const BUTTONS = new Set(['left', 'right', 'middle'])
const BUTTON_ACTIONS = new Set(['down', 'up', 'click', 'double'])
const MODIFIER_ALIASES = new Map([
  ['ctrl', 'ctrl'], ['control', 'ctrl'],
  ['alt', 'alt'], ['option', 'alt'],
  ['shift', 'shift'],
  ['win', 'win'], ['meta', 'win'], ['cmd', 'win'], ['super', 'win'],
])
const NAMED_KEYS = new Set([
  'escape', 'esc', 'tab', 'backspace', 'delete', 'insert', 'enter', 'return',
  'space', 'up', 'down', 'left', 'right', 'home', 'end', 'pageup', 'pagedown',
  'win', 'f1', 'f2', 'f3', 'f4', 'f5', 'f6', 'f7', 'f8', 'f9', 'f10', 'f11', 'f12',
])

/**
 * Validate and canonicalize an untrusted JSON input event.
 * Returns { ok: true, event } or { ok: false, error }.
 */
export function normalizeInput(raw) {
  if (raw === null || typeof raw !== 'object' || Array.isArray(raw)) {
    return { ok: false, error: 'invalid input event' }
  }
  const type = typeof raw.type === 'string' ? raw.type.toLowerCase() : ''

  if (type === 'move') {
    const x = Number(raw.x)
    const y = Number(raw.y)
    if (!Number.isFinite(x) || !Number.isFinite(y) || x < 0 || x > 1 || y < 0 || y > 1) {
      return { ok: false, error: 'x and y must be normalized numbers between 0 and 1' }
    }
    return { ok: true, event: { type: 'move', x, y } }
  }

  if (type === 'button') {
    const button = typeof raw.button === 'string' ? raw.button.toLowerCase() : 'left'
    const action = typeof raw.action === 'string' ? raw.action.toLowerCase() : 'click'
    if (!BUTTONS.has(button) || !BUTTON_ACTIONS.has(action)) {
      return { ok: false, error: 'invalid mouse button or action' }
    }
    return { ok: true, event: { type: 'button', button, action } }
  }

  if (type === 'wheel') {
    const deltaY = Number(raw.deltaY)
    if (!Number.isInteger(deltaY) || deltaY === 0 || Math.abs(deltaY) > 40) {
      return { ok: false, error: 'deltaY must be a non-zero integer between -40 and 40' }
    }
    return { ok: true, event: { type: 'wheel', deltaY } }
  }

  if (type === 'text') {
    if (typeof raw.text !== 'string' || raw.text.length === 0 || raw.text.length > 4000 || raw.text.includes('\u0000')) {
      return { ok: false, error: 'text must contain 1..4000 characters and no NUL' }
    }
    return { ok: true, event: { type: 'text', text: raw.text } }
  }

  if (type === 'key') {
    const key = typeof raw.key === 'string' ? raw.key.toLowerCase() : ''
    const validKey = NAMED_KEYS.has(key) || /^[a-z0-9]$/.test(key)
    if (!validKey) return { ok: false, error: 'unsupported key name' }
    const rawModifiers = raw.modifiers === undefined ? [] : raw.modifiers
    if (!Array.isArray(rawModifiers) || rawModifiers.length > 4) {
      return { ok: false, error: 'modifiers must be an array with at most 4 entries' }
    }
    const modifiers = []
    for (const item of rawModifiers) {
      const name = typeof item === 'string' ? MODIFIER_ALIASES.get(item.toLowerCase()) : undefined
      if (name === undefined) return { ok: false, error: 'unsupported modifier' }
      if (!modifiers.includes(name)) modifiers.push(name)
    }
    return { ok: true, event: { type: 'key', key, modifiers } }
  }

  return { ok: false, error: 'unsupported input event type' }
}

export class InputController {
  constructor(options = {}) {
    this.platform = options.platform ?? process.platform
    this.root = options.root ?? ROOT
    this.enabled = options.enabled !== false
    this.child = undefined
    this.pending = new Map()
    this.nextId = 1
    this.stderrTail = ''
    // Compile the Win32 helper in the background so the first phone gesture is instant.
    if (this.supported) {
      try { this._start() } catch { /* send() will retry and surface the error */ }
    }
  }

  get supported() {
    return this.enabled && this.platform === 'win32'
  }

  _rejectAll(error) {
    for (const item of this.pending.values()) {
      clearTimeout(item.timer)
      item.reject(error)
    }
    this.pending.clear()
  }

  _start() {
    if (this.child !== undefined) return
    const child = spawn('powershell.exe', [
      '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
      '-File', join(this.root, 'input-helper.ps1'),
    ], { stdio: ['pipe', 'pipe', 'pipe'], windowsHide: true })
    this.child = child
    this.stderrTail = ''
    const rl = createInterface({ input: child.stdout })
    rl.on('line', (line) => {
      let ack
      try { ack = JSON.parse(line) } catch { return }
      const item = this.pending.get(ack?.id)
      if (item === undefined) return
      this.pending.delete(ack.id)
      clearTimeout(item.timer)
      if (ack.ok === true) item.resolve({ ok: true })
      else item.reject(new Error(typeof ack.error === 'string' ? ack.error : 'input helper failed'))
    })
    child.stderr.on('data', (chunk) => {
      this.stderrTail = (this.stderrTail + String(chunk)).slice(-2000)
    })
    child.stdin.on('error', () => { /* exit handler rejects pending calls */ })
    child.on('exit', (code) => {
      if (this.child !== child) return
      this.child = undefined
      this._rejectAll(new Error(`input helper exited (${code ?? 'unknown'})`))
    })
    child.on('error', (error) => {
      if (this.child !== child) return
      this.child = undefined
      this._rejectAll(error)
    })
  }

  /** Execute one already-normalized event. Resolves after the helper confirms it. */
  send(event) {
    if (!this.supported) {
      return Promise.resolve({
        ok: false,
        error: this.enabled ? 'input_supported_only_on_windows_desktop' : 'input_disabled',
      })
    }
    try { this._start() } catch (error) { return Promise.reject(error) }
    const child = this.child
    if (child === undefined || !child.stdin.writable) {
      return Promise.reject(new Error('input helper is not available'))
    }
    const id = this.nextId++
    const payload = JSON.stringify({ ...event, id }) + '\n'
    // Typing a long string is paced by the helper; allow enough time for its ack.
    const timeoutMs = event.type === 'text'
      ? 5000 + event.text.length * 8
      : (id === 1 ? 15000 : 4000)
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        if (this.pending.delete(id)) reject(new Error('input helper timeout'))
      }, timeoutMs)
      this.pending.set(id, { resolve, reject, timer })
      try {
        child.stdin.write(payload, (error) => {
          if (error && this.pending.delete(id)) {
            clearTimeout(timer)
            reject(error)
          }
        })
      } catch (error) {
        if (this.pending.delete(id)) {
          clearTimeout(timer)
          reject(error)
        }
      }
    })
  }

  dispose() {
    this._rejectAll(new Error('input controller disposed'))
    const child = this.child
    this.child = undefined
    if (child !== undefined) {
      try { child.stdin.end() } catch { /* ignore */ }
      try { child.kill() } catch { /* ignore */ }
    }
  }
}
