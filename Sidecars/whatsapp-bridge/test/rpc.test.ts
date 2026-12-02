import assert from 'node:assert/strict'
import { PassThrough } from 'node:stream'
import { test } from 'node:test'
import { createMethods } from '../src/methods.ts'
import { ErrorCode, RpcServer } from '../src/rpc.ts'
import { FakeBackend, makeServer, type Reply } from './support.ts'

test('status devolve o estado no formato do contrato', async () => {
  const { call } = makeServer()
  const reply = await call('status', undefined, 7)
  assert.deepEqual(reply, { jsonrpc: '2.0', id: 7, result: { state: 'disconnected', me: null, lastSyncAt: null } })
})

test('connect exige sessionDir e responde ok', async () => {
  const backend = new FakeBackend()
  const { call } = makeServer(backend)
  assert.equal((await call('connect', {})).error?.code, ErrorCode.invalidParams)
  assert.deepEqual((await call('connect', { sessionDir: '/tmp/sessao' })).result, { ok: true })
  assert.deepEqual(backend.calls, ['connect:/tmp/sessao'])
})

test('disconnect só apaga a sessão quando pedem', async () => {
  const backend = new FakeBackend()
  const { call } = makeServer(backend)
  await call('disconnect', { wipeSession: true })
  await call('disconnect', {})
  assert.deepEqual(backend.calls, ['disconnect:true', 'disconnect:false'])
})

test('listChats e history usam os limites padrão do contrato', async () => {
  const backend = new FakeBackend()
  const { call } = makeServer(backend)
  await call('listChats', { query: null })
  await call('listChats', { query: 'ana', limit: 10 })
  await call('history', { chat: '5511900000001@s.whatsapp.net', since: '2026-12-02T00:00:00-03:00' })
  assert.deepEqual(backend.calls, [
    'listChats:null:50',
    'listChats:ana:10',
    'history:5511900000001@s.whatsapp.net:2026-12-02T03:00:00.000Z:200',
  ])
  assert.equal((await call('history', { chat: 'x', since: 'ontem' })).error?.code, ErrorCode.invalidParams)
})

test('linha que não é JSON-RPC volta como erro, sem derrubar o servidor', async () => {
  const { server, out } = makeServer()
  await server.handle('isto não é json')
  await server.handle('{"id":1,"method":"status"}')
  await server.handle('[]')
  assert.deepEqual(out.map((reply) => reply.error?.code), [ErrorCode.parse, ErrorCode.invalidRequest, ErrorCode.invalidRequest])
})

test('pedido sem id é notificação e não tem resposta', async () => {
  const backend = new FakeBackend()
  const { server, out } = makeServer(backend)
  await server.handle('{"jsonrpc":"2.0","method":"status"}')
  assert.deepEqual(out, [])
  assert.deepEqual(backend.calls, ['status'])
})

test('erro inesperado não leva a mensagem original para o Helper', async () => {
  const backend = new FakeBackend()
  backend.listChats = () => {
    throw new TypeError('conteúdo de uma conversa que não pode vazar')
  }
  const { call } = makeServer(backend)
  const reply = await call('listChats', {})
  assert.equal(reply.error?.code, ErrorCode.application)
  assert.equal(reply.error?.message.includes('conversa'), false)
})

test('atende uma mensagem por linha e termina quando a entrada fecha', async () => {
  const out: Reply[] = []
  const server = new RpcServer(createMethods(new FakeBackend()), (line) => out.push(JSON.parse(line) as Reply))
  const input = new PassThrough()
  const done = server.listen(input)
  input.write('{"jsonrpc":"2.0","id":1,"method":"status"}\n\n{"jsonrpc":"2.0","id":2,"method":"nada"}\n')
  input.end()
  await done
  await new Promise((resolve) => setImmediate(resolve))
  // A ordem das respostas não é garantida: cada uma carrega o id do pedido.
  assert.deepEqual(out.map((reply) => reply.id).sort(), [1, 2])
  assert.equal(out.find((reply) => reply.id === 2)?.error?.code, ErrorCode.methodNotFound)
})
