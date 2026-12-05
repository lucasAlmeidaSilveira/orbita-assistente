// O bridge é somente leitura por construção. Estes testes travam a superfície RPC na lista
// de docs/CONTRACTS.md (seção 9) e falham se aparecer qualquer método a mais. Não desative.
import assert from 'node:assert/strict'
import { readFileSync, readdirSync } from 'node:fs'
import { join } from 'node:path'
import { test } from 'node:test'
import { NEXT_BATCH } from '../src/backlog.ts'
import { createMethods, createNotifier } from '../src/methods.ts'
import { METHODS, NOTIFICATIONS } from '../src/protocol.ts'
import { ErrorCode } from '../src/rpc.ts'
import { FakeBackend, makeServer } from './support.ts'

const CONTRACT_METHODS = ['audio', 'connect', 'disconnect', 'history', 'listChats', 'status']
const CONTRACT_NOTIFICATIONS = ['message', 'qr', 'status']

/** O único arquivo que pode mandar um nó ao WhatsApp: o pedido do próximo lote do pendente. */
const BACKLOG = 'backlog.ts'

const root = join(import.meta.dirname, '..')
const sources = readdirSync(join(root, 'src'), { recursive: true, encoding: 'utf8' })
  .filter((file) => file.endsWith('.ts'))
  .map((file) => ({ file, text: readFileSync(join(root, 'src', file), 'utf8') }))

/** Nomes da primeira coluna de uma tabela do contrato, dentro da seção do whatsapp-bridge. */
function contractTable(heading: string): string[] {
  const contract = readFileSync(join(root, '..', '..', 'docs', 'CONTRACTS.md'), 'utf8')
  const start = contract.indexOf('### `whatsapp-bridge`')
  assert.notEqual(start, -1, 'seção do whatsapp-bridge não encontrada em CONTRACTS.md')
  const section = contract.slice(start, contract.indexOf('### `agent-bridge`'))
  const table = section.slice(section.indexOf(`| ${heading} |`))
  const names: string[] = []
  for (const line of table.split('\n').slice(2)) {
    const name = /^\| `(\w+)` \|/.exec(line)?.[1]
    if (!name) break
    names.push(name)
  }
  return names.sort()
}

test('a superfície RPC é exatamente a lista do contrato', () => {
  const exposed = Object.keys(createMethods(new FakeBackend())).sort()
  assert.deepEqual(exposed, CONTRACT_METHODS)
  assert.deepEqual([...METHODS].sort(), CONTRACT_METHODS)
})

test('a lista de métodos bate com a tabela de docs/CONTRACTS.md', () => {
  assert.deepEqual(contractTable('Método'), CONTRACT_METHODS)
  assert.deepEqual(contractTable('Notificação'), CONTRACT_NOTIFICATIONS)
})

test('qualquer método fora da lista é recusado', async () => {
  const { call } = makeServer()
  const outside = [
    'send', 'sendMessage', 'sendText', 'reply', 'react', 'edit', 'delete', 'deleteMessage',
    'markRead', 'readMessages', 'archive', 'typing', 'presence', 'logout', 'constructor',
    'toString', '__proto__', 'hasOwnProperty',
  ]
  for (const method of outside) {
    const reply = await call(method, {})
    assert.equal(reply.error?.code, ErrorCode.methodNotFound, method)
    assert.equal(reply.result, undefined, method)
  }
})

test('só as notificações do contrato saem do bridge', () => {
  assert.deepEqual([...NOTIFICATIONS].sort(), CONTRACT_NOTIFICATIONS)
  const sent: string[] = []
  const notify = createNotifier((method) => sent.push(method))
  notify('qr', { code: 'abc' })
  // @ts-expect-error notificação fora do contrato nem compila
  assert.throws(() => notify('typing', {}))
  assert.deepEqual(sent, ['qr'])
})

test('o código não chama nenhuma função de escrita do Baileys', () => {
  const forbidden = [
    'sendMessage', 'relayMessage', 'readMessages', 'sendReceipt', 'sendReceipts', 'sendPresenceUpdate',
    'presenceSubscribe', 'chatModify', 'updateProfileStatus', 'updateProfileName', 'updateProfilePicture',
    'removeProfilePicture', 'updateBlockStatus', 'groupCreate', 'groupLeave', 'groupUpdateSubject',
    'groupUpdateDescription', 'groupParticipantsUpdate', 'groupSettingUpdate', 'groupAcceptInvite',
    'rejectCall', 'sendNode', 'updateMediaMessage', 'star', 'addChatLabel', 'addMessageLabel',
    'newsletterCreate', 'newsletterFollow', 'requestPairingCode', 'appPatch',
  ]
  for (const { file, text } of sources) {
    for (const name of forbidden) {
      // A exceção única: o pedido do próximo lote do pendente, travado no teste abaixo.
      if (name === 'sendNode' && file === BACKLOG) continue
      assert.equal(new RegExp(`\\b${name}\\b`).test(text), false, `${file} usa ${name}`)
    }
  }
})

test('o único sendNode é o pedido do próximo lote do pendente, e só em backlog.ts', () => {
  assert.deepEqual(NEXT_BATCH, { tag: 'ib', attrs: {}, content: [{ tag: 'offline_batch', attrs: { count: '100' } }] })
  const backlog = sources.find(({ file }) => file === BACKLOG)
  assert.ok(backlog, 'backlog.ts não encontrado: o teste perdeu o alvo')
  const calls = [...backlog.text.matchAll(/\bsendNode\s*\(([^)]*)\)/g)].map((match) => match[1]!.trim())
  assert.deepEqual(calls, ['NEXT_BATCH'])
})

test('do socket do Baileys só se usa o que lê ou encerra a sessão', () => {
  // `resyncAppState` só pede o estado da conta (a agenda): não manda mudança nenhuma.
  const allowed = new Set(['ev', 'user', 'logout', 'end', 'groupFetchAllParticipating', 'resyncAppState'])
  // O pendente ouve os avisos do servidor (`ws`), pede o próximo lote e, sem fim, encerra para reconectar.
  const backlogAllowed = new Set(['ws', 'sendNode', 'end'])
  let uses = 0
  for (const { file, text } of sources) {
    for (const match of text.matchAll(/\bsocket\??\.(\w+)/g)) {
      uses += 1
      assert.ok((file === BACKLOG ? backlogAllowed : allowed).has(match[1]!), `${file} usa socket.${match[1]}`)
    }
  }
  assert.ok(uses > 0, 'nenhum uso do socket encontrado: o teste perdeu o alvo')
})
