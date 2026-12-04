import assert from 'node:assert/strict'
import { randomBytes } from 'node:crypto'
import { mkdtemp, readFile, readdir, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { setTimeout as sleep } from 'node:timers/promises'
import { test, type TestContext } from 'node:test'
import { Agenda, AGENDA_ENTRY } from '../src/agenda.ts'
import { Memory } from '../src/memory.ts'
import { openSession } from '../src/session.ts'
import { Vault } from '../src/vault.ts'
import { needsAgenda } from '../src/whatsapp.ts'

const GUIDO = '5511900000005@s.whatsapp.net'
const GUIDO_LID = '555555555555555@lid'
const ANA = '5511900000001@s.whatsapp.net'
const BRUNO = '5511900000002@s.whatsapp.net'
const CARLA = '5511900000003@s.whatsapp.net'
const GROUP = '120363000000000001@g.us'

async function temporaryVault(t: TestContext, key = randomBytes(32)): Promise<{ vault: Vault; folder: string; key: Buffer }> {
  const root = await mkdtemp(join(tmpdir(), 'orbita-agenda-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const folder = join(root, 'sessao')
  const vault = new Vault(folder, key)
  await vault.open()
  return { vault, folder, key }
}

test('agenda: o nome salvo vale mais que o do perfil, e o do perfil cobre quem não está salvo', () => {
  const agenda = new Agenda()
  assert.equal(agenda.learn(GUIDO, { profile: 'Guido' }), true)
  assert.equal(agenda.nameOf(GUIDO), 'Guido')
  agenda.learn(GUIDO, { saved: 'Guido Arte Própria' })
  agenda.learn(GUIDO, { profile: 'Guido 🎨' })
  assert.equal(agenda.nameOf(GUIDO), 'Guido Arte Própria')
  assert.deepEqual(agenda.namesOf(GUIDO), ['Guido Arte Própria', 'Guido 🎨'])
  assert.equal(agenda.learn(GUIDO, { saved: 'Guido Arte Própria' }), false, 'nada mudou')
  assert.equal(agenda.learn(ANA, { saved: '   ' }), false, 'nome vazio não cria ninguém')
  assert.equal(agenda.nameOf(ANA), null)
})

test('agenda: só quem está salvo ou já conversou direto vira conversa na lista', () => {
  const agenda = new Agenda()
  agenda.learn(GUIDO, { saved: 'Guido Arte Própria' })
  agenda.learn(ANA, { profile: 'Ana', direct: true })
  agenda.learn(BRUNO, { profile: 'Bruno do grupo' })
  assert.deepEqual([...agenda.listed()].sort(), [ANA, GUIDO].sort())
  assert.equal(agenda.savedCount, 1)
})

test('agenda: grava cifrada, volta depois de reiniciar e não deixa o nome em texto puro', async (t) => {
  const { vault, folder, key } = await temporaryVault(t)
  const agenda = new Agenda({ delayMs: 60_000 })
  await agenda.open(vault)
  agenda.learn(GUIDO, { saved: 'Guido Arte Própria', profile: 'Guido' })
  agenda.learn(ANA, { profile: 'Ana', direct: true })
  await agenda.flush()

  for (const file of await readdir(folder)) {
    const raw = await readFile(join(folder, file))
    assert.equal(raw.includes('Guido'), false)
    assert.equal(raw.includes('5511900000005'), false)
  }

  const restarted = new Agenda()
  await restarted.open(new Vault(folder, key))
  assert.equal(restarted.nameOf(GUIDO), 'Guido Arte Própria')
  assert.equal(restarted.nameOf(ANA), 'Ana')
  assert.deepEqual([...restarted.listed()].sort(), [ANA, GUIDO].sort())
})

test('agenda: grava sozinha depois da pausa, em lote', async (t) => {
  const { vault, folder, key } = await temporaryVault(t)
  const agenda = new Agenda({ delayMs: 20 })
  await agenda.open(vault)
  agenda.learn(GUIDO, { saved: 'Guido Arte Própria' })
  agenda.learn(ANA, { saved: 'Ana' })
  await sleep(80)
  const text = await new Vault(folder, key).read(AGENDA_ENTRY)
  assert.ok(text?.includes('Guido Arte Própria'))
  assert.ok(text?.includes('Ana'))
})

test('agenda: esquecida junto com a sessão, não grava mais nada', async (t) => {
  const { vault, folder, key } = await temporaryVault(t)
  const agenda = new Agenda({ delayMs: 20 })
  await agenda.open(vault)
  agenda.learn(GUIDO, { saved: 'Guido Arte Própria' })
  agenda.forget()
  await sleep(60)
  assert.equal(await new Vault(folder, key).read(AGENDA_ENTRY), null)
  assert.equal(agenda.nameOf(GUIDO), null)
  agenda.learn(ANA, { saved: 'Ana' })
  await agenda.flush()
  assert.equal(await new Vault(folder, key).read(AGENDA_ENTRY), null, 'sem pasta, só memória')
})

test('agenda: arquivo estragado ou de outro formato vira agenda vazia, sem erro', async (t) => {
  const { vault } = await temporaryVault(t)
  for (const text of ['não é json', '{"people": "x"}', '{"people": [[1, "a"], ["", "b"], ["x@s.whatsapp.net", null, null, 0]]}']) {
    await vault.write(AGENDA_ENTRY, text)
    const agenda = new Agenda()
    await agenda.open(vault)
    assert.equal(agenda.size, 0, text)
  }
})

test('agenda: o que se sabia pelo LID passa para o telefone', () => {
  const agenda = new Agenda()
  agenda.learn(GUIDO_LID, { saved: 'Guido Arte Própria' })
  agenda.learn(GUIDO, { profile: 'Guido', direct: true })
  agenda.rekey(GUIDO_LID, GUIDO)
  assert.equal(agenda.nameOf(GUIDO_LID), null)
  assert.equal(agenda.nameOf(GUIDO), 'Guido Arte Própria')
  assert.deepEqual([...agenda.listed()], [GUIDO])
})

test('agenda: no teto sai primeiro quem só tem nome de perfil, e a agenda do telefone fica', () => {
  const agenda = new Agenda({ cap: 3 })
  agenda.learn(GUIDO, { saved: 'Guido Arte Própria' })
  agenda.learn(BRUNO, { profile: 'Bruno do grupo' })
  agenda.learn(ANA, { profile: 'Ana', direct: true })
  agenda.learn(CARLA, { saved: 'Carla' })
  assert.equal(agenda.size, 3)
  assert.equal(agenda.nameOf(BRUNO), null)
  agenda.learn('5511900000009@s.whatsapp.net', { saved: 'Davi' })
  assert.equal(agenda.nameOf(ANA), null, 'depois, quem não está salvo')
  assert.equal(agenda.nameOf(GUIDO), 'Guido Arte Própria')
})

test('lista: contato salvo aparece sem mensagem recente e a busca acha por qualquer nome ou pelo número', () => {
  const now = Date.parse('2026-12-04T15:00:00Z')
  const memory = new Memory({ days: 8, perChat: 50, total: 100 }, () => now)
  memory.upsertChat({ id: GROUP, name: 'Grupo Produção', isGroup: true, participantCount: 14 })
  memory.upsertChat({ id: ANA, name: '+55 11 90000-0001', isGroup: false, lastMessageAt: Date.parse('2026-12-04T14:00:00Z') })
  const agenda = new Agenda()
  agenda.learn(GUIDO, { saved: 'Guido Arte Própria', profile: 'Guido 🎨' })
  agenda.learn(ANA, { profile: 'Ana', direct: true })
  agenda.learn(BRUNO, { profile: 'Bruno do grupo' })

  const all = memory.listChats(null, 50, agenda)
  assert.deepEqual(all.map((chat) => [chat.id, chat.name]), [
    [ANA, 'Ana'],
    [GROUP, 'Grupo Produção'],
    [GUIDO, 'Guido Arte Própria'],
  ], 'a recente primeiro, depois por nome; quem só é do grupo não vira conversa')
  assert.equal(all.find((chat) => chat.id === GUIDO)?.isGroup, false)

  const names = (query: string) => memory.listChats(query, 50, agenda).map((chat) => chat.name)
  assert.deepEqual(names('Guido Arte Própria'), ['Guido Arte Própria'])
  assert.deepEqual(names('guido propria'), ['Guido Arte Própria'], 'sem acento e em qualquer ordem')
  assert.deepEqual(names('ARTE'), ['Guido Arte Própria'])
  assert.deepEqual(names('🎨'), ['Guido Arte Própria'], 'pelo nome do perfil também')
  assert.deepEqual(names('11 90000-0005'), ['Guido Arte Própria'], 'pelos dígitos do número')
  assert.deepEqual(names('+55 (11) 90000-0005'), ['Guido Arte Própria'], 'com DDI, parênteses e traço')
  assert.deepEqual(names('producao'), ['Grupo Produção'])
  assert.deepEqual(names('guido ana'), [], 'todas as palavras no mesmo nome')
  assert.deepEqual(memory.listChats(null, 50).map((chat) => chat.id), [ANA, GROUP], 'sem agenda, só o que está em memória')
  memory.upsertChat({ id: '120363000000000002@g.us', name: 'Formatura 0000', isGroup: true })
  assert.deepEqual(names('Formatura 0000'), ['Formatura 0000'], 'busca com letras é nome: o 0000 dos telefones não entra')
})

test('sessão antiga sem nenhum nome salvo pede a agenda; a recém-pareada e a que já tem, não', () => {
  const session = (registered: boolean, synced: boolean) => ({ isRegistered: () => registered, syncedBefore: () => synced })
  const empty = new Agenda()
  const full = new Agenda()
  full.learn(GUIDO, { saved: 'Guido Arte Própria' })
  assert.equal(needsAgenda(session(true, true), empty), true)
  assert.equal(needsAgenda(session(true, true), full), false)
  assert.equal(needsAgenda(session(true, false), empty), false, 'a primeira sincronização traz os contatos sozinha')
  assert.equal(needsAgenda(session(false, false), empty), false, 'sem QR lido não há o que pedir')
})

test('a sessão esquece a versão dos contatos e mais nada', async (t) => {
  const { vault, folder, key } = await temporaryVault(t)
  const session = await openSession(vault)
  assert.equal(session.syncedBefore(), false)
  session.state.creds.accountSyncCounter = 1
  assert.equal(session.syncedBefore(), true)
  const state = { version: 7, hash: Buffer.alloc(128), indexValueMap: {} }
  await session.state.keys.set({ 'app-state-sync-version': { critical_unblock_low: state, regular_high: state } })
  await session.forgetContactsVersion()

  const reopened = await openSession(new Vault(folder, key))
  const versions = await reopened.state.keys.get('app-state-sync-version', ['critical_unblock_low', 'regular_high'])
  assert.equal(versions.critical_unblock_low, undefined)
  assert.equal(versions.regular_high?.version, 7)
})
