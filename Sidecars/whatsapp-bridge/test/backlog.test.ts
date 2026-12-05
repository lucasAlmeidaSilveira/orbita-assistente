// O pendente: o que chegou com o bridge fora do ar. O servidor entrega em lotes pedidos pelo
// cliente; sem o pedido dos lotes seguintes, as mensagens novas ficam presas atrás dele.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { BinaryNode } from 'baileys'
import { drainBacklog, NEXT_BATCH, type BacklogSocket } from '../src/backlog.ts'
import { notifies, PENDING_WINDOW_MS } from '../src/whatsapp.ts'

/** Socket de mentira: guarda o que foi mandado e deixa o teste fazer o servidor avisar. */
function fakeSocket() {
  const listeners = new Map<string, ((node: BinaryNode) => void)[]>()
  const sent: BinaryNode[] = []
  const ended: (Error | undefined)[] = []
  const socket: BacklogSocket = {
    ws: {
      on: (event, listener) => listeners.set(event, [...(listeners.get(event) ?? []), listener]),
    },
    sendNode: async (node) => {
      sent.push(node)
    },
    end: async (error) => {
      ended.push(error)
    },
  }
  const server = (event: string, node: BinaryNode) => listeners.get(event)?.forEach((listener) => listener(node))
  return { socket, sent, ended, server }
}

/** Relógio de mentira: cada `tick` roda o que está agendado uma vez. */
function fakeClock() {
  let run: (() => void) | null = null
  let stops = 0
  return {
    every: (callback: () => void) => {
      run = callback
      return () => {
        run = null
        stops += 1
      }
    },
    tick: (times = 1) => {
      for (let i = 0; i < times; i++) run?.()
    },
    get running() {
      return run !== null
    },
    get stops() {
      return stops
    },
  }
}

const preview = (count: number): BinaryNode => ({
  tag: 'ib',
  attrs: {},
  content: [{ tag: 'offline_preview', attrs: { count: String(count), message: String(Math.floor(count / 2)) } }],
})
const offline = (count: number): BinaryNode => ({ tag: 'ib', attrs: {}, content: [{ tag: 'offline', attrs: { count: String(count) } }] })

test('pendente: pede o próximo lote até o servidor avisar o fim, e só esse pedido', () => {
  const { socket, sent, server } = fakeSocket()
  const clock = fakeClock()
  const logs: string[] = []
  drainBacklog(socket, { isCurrent: () => true, log: (text) => logs.push(text), every: clock.every })

  server('CB:ib,,offline_preview', preview(788))
  clock.tick(3)
  assert.equal(sent.length, 3)
  server('CB:ib,,offline', offline(788))
  clock.tick(5)

  assert.equal(sent.length, 3, 'depois do fim não pede mais nada')
  assert.ok(sent.every((node) => node === NEXT_BATCH))
  assert.equal(clock.running, false)
  // Só contagens no log: nada de quem mandou nem do que foi dito.
  assert.deepEqual(logs, ['pendente: 788 itens (394 mensagens)', 'pendente entregue: 788 itens em 4 lotes'])
})

test('pendente: sem prévia não há o que pedir', () => {
  const { socket, sent, server } = fakeSocket()
  const clock = fakeClock()
  const logs: string[] = []
  drainBacklog(socket, { isCurrent: () => true, log: (text) => logs.push(text), every: clock.every })

  server('CB:ib,,offline', offline(0))
  clock.tick(3)
  assert.equal(sent.length, 0)
  assert.equal(clock.running, false)
  assert.deepEqual(logs, ['pendente entregue: 0 itens em 0 lotes'])
})

test('pendente: o socket que caiu ou foi trocado para de pedir', () => {
  const { socket, sent, server } = fakeSocket()
  const clock = fakeClock()
  let current = true
  drainBacklog(socket, { isCurrent: () => current, log: () => {}, every: clock.every })

  server('CB:ib,,offline_preview', preview(500))
  clock.tick(2)
  current = false
  clock.tick(3)
  assert.equal(sent.length, 2)
  assert.equal(clock.running, false)
})

test('pendente: uma segunda prévia no mesmo socket não abre outro relógio', () => {
  const { socket, server } = fakeSocket()
  let clocks = 0
  drainBacklog(socket, {
    isCurrent: () => true,
    log: () => {},
    every: () => {
      clocks += 1
      return () => {}
    },
  })
  server('CB:ib,,offline_preview', preview(300))
  server('CB:ib,,offline_preview', preview(300))
  assert.equal(clocks, 1)
})

test('pendente: sem fim depois de muitos lotes, encerra o socket uma vez para reconectar', () => {
  const { socket, sent, ended, server } = fakeSocket()
  const clock = fakeClock()
  const logs: string[] = []
  drainBacklog(socket, { isCurrent: () => true, log: (text) => logs.push(text), every: clock.every })

  // 1.000 itens: o limite é 40 pedidos (o mínimo), porque 1.000 / 50 + 20 também dá 40.
  server('CB:ib,,offline_preview', preview(1_000))
  clock.tick(40)
  assert.equal(sent.length, 40)
  assert.equal(ended.length, 0)
  clock.tick(1)
  assert.equal(ended.length, 1)
  assert.equal(clock.running, false)
  clock.tick(5)
  assert.equal(sent.length, 40)
  assert.equal(ended.length, 1)
  assert.equal(logs.at(-1), 'o pendente não terminou em 41 lotes; reconectando')
})

test('pendente: fila grande ganha mais pedidos antes de desistir', () => {
  const { socket, sent, ended, server } = fakeSocket()
  const clock = fakeClock()
  drainBacklog(socket, { isCurrent: () => true, log: () => {}, every: clock.every })

  // 10.000 itens: 10.000 / 50 + 20 = 220 pedidos.
  server('CB:ib,,offline_preview', preview(10_000))
  clock.tick(220)
  assert.equal(ended.length, 0)
  clock.tick(1)
  assert.equal(sent.length, 220)
  assert.equal(ended.length, 1)
})

test('aviso ao Helper: o que chegou agora e o pendente das últimas 24 h; histórico nunca', () => {
  const now = Date.parse('2026-12-04T22:00:00.000Z')
  const at = (ms: number) => new Date(ms).toISOString()

  assert.equal(notifies('live', at(now - 10 * PENDING_WINDOW_MS), now), true)
  assert.equal(notifies('history', at(now - 60_000), now), false)
  assert.equal(notifies('pending', at(now - 60_000), now), true)
  assert.equal(notifies('pending', at(now - PENDING_WINDOW_MS), now), true)
  assert.equal(notifies('pending', at(now - PENDING_WINDOW_MS - 1_000), now), false)
  assert.equal(notifies('pending', 'data estranha', now), false)
})
