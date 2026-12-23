import test from 'node:test'
import assert from 'node:assert/strict'
import { InputController, normalizeInput } from '../input.js'

test('normalizes valid pointer, wheel and button events', () => {
  assert.deepEqual(normalizeInput({ type: 'move', x: 0.5, y: 0.25 }), { ok: true, event: { type: 'move', x: 0.5, y: 0.25 } })
  assert.deepEqual(normalizeInput({ type: 'button', button: 'RIGHT', action: 'click' }), { ok: true, event: { type: 'button', button: 'right', action: 'click' } })
  assert.deepEqual(normalizeInput({ type: 'wheel', deltaY: -3 }), { ok: true, event: { type: 'wheel', deltaY: -3 } })
})

test('rejects malformed or out-of-range events', () => {
  assert.equal(normalizeInput({ type: 'move', x: 1.2, y: 0.5 }).ok, false)
  assert.equal(normalizeInput({ type: 'move', x: 'oops', y: 0.5 }).ok, false)
  assert.equal(normalizeInput({ type: 'button', button: 'side', action: 'click' }).ok, false)
  assert.equal(normalizeInput({ type: 'wheel', deltaY: 999 }).ok, false)
  assert.equal(normalizeInput({ type: 'text', text: 'bad\u0000text' }).ok, false)
  assert.equal(normalizeInput(null).ok, false)
})

test('normalizes key chords and rejects unknown keys or modifiers', () => {
  assert.deepEqual(
    normalizeInput({ type: 'key', key: 'C', modifiers: ['control', 'cmd'] }),
    { ok: true, event: { type: 'key', key: 'c', modifiers: ['ctrl', 'win'] } },
  )
  assert.equal(normalizeInput({ type: 'key', key: 'definitely not a key', modifiers: [] }).ok, false)
  assert.equal(normalizeInput({ type: 'key', key: 'a', modifiers: ['shell'] }).ok, false)
})

test('non-Windows controllers report unsupported without spawning a helper', async () => {
  const controller = new InputController({ platform: 'darwin' })
  const result = await controller.send({ type: 'move', x: 0.5, y: 0.5 })
  assert.equal(result.ok, false)
  assert.match(result.error, /windows/)
})
