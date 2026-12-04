import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { WAMessage } from 'baileys'
import { convertMessage, displayNumber, type Directory } from '../src/convert.ts'
import { scrub } from '../src/log.ts'
import { Memory } from '../src/memory.ts'
import type { Message } from '../src/protocol.ts'

const ME = '5511999990000@s.whatsapp.net'
const ME_LID = '111111111111111@lid'
const ANA = '5511900000001@s.whatsapp.net'
const ANA_LID = '222222222222222@lid'
const THIAGO = '5511900000002@s.whatsapp.net'
const GROUP = '120363000000000001@g.us'
const SENT = 1_796_212_800 // 2026-12-02T12:00:00Z

const directory: Directory = {
  me: () => ({ pn: ME, lid: ME_LID }),
  phoneOf: (lid) => ({ [ANA_LID]: ANA, [ME_LID]: ME } as Record<string, string>)[lid] ?? null,
  nameOf: (jid) => ({ [ANA]: 'Ana', [THIAGO]: 'Thiago', [GROUP]: 'Grupo Produção' } as Record<string, string>)[jid] ?? null,
}

function raw(partial: Partial<WAMessage> & { key: WAMessage['key'] }): WAMessage {
  return { messageTimestamp: SENT, ...partial } as WAMessage
}

test('conversa direta com texto simples', () => {
  const message = convertMessage(raw({ key: { remoteJid: ANA, id: 'M1', fromMe: false }, message: { conversation: ' Consegue me mandar o orçamento? ' } }), directory)
  assert.deepEqual(message, {
    id: 'M1', chat: ANA, chatName: 'Ana', isGroup: false, sender: ANA, senderName: 'Ana',
    text: 'Consegue me mandar o orçamento?', mentionsMe: false, quoted: null, attachments: [],
    audioPath: null, sentAt: '2026-12-02T12:00:00.000Z',
  })
})

test('LID vira telefone quando o WhatsApp informa, na conversa e no remetente', () => {
  const direct = convertMessage(raw({ key: { remoteJid: ANA_LID, id: 'M2', fromMe: false }, message: { conversation: 'oi' } }), directory)
  assert.equal(direct?.chat, ANA)
  assert.equal(direct?.sender, ANA)

  const alt = convertMessage(raw({
    key: { remoteJid: '999@lid', remoteJidAlt: THIAGO, id: 'M3', fromMe: false },
    message: { conversation: 'oi' },
  }), directory)
  assert.equal(alt?.chat, THIAGO)

  const group = convertMessage(raw({
    key: { remoteJid: GROUP, participant: ANA_LID, id: 'M4', fromMe: false },
    message: { conversation: 'bom dia' },
  }), directory)
  assert.equal(group?.chat, GROUP)
  assert.equal(group?.isGroup, true)
  assert.equal(group?.chatName, 'Grupo Produção')
  assert.equal(group?.sender, ANA)
  assert.equal(group?.senderName, 'Ana')
})

test('menção por @ e resposta a mensagem minha marcam mentionsMe', () => {
  const mention = convertMessage(raw({
    key: { remoteJid: GROUP, participant: THIAGO, id: 'M5', fromMe: false },
    message: { extendedTextMessage: { text: '@Lucas consegue ver isso hoje?', contextInfo: { mentionedJid: [ME_LID] } } },
  }), directory)
  assert.equal(mention?.mentionsMe, true)

  const reply = convertMessage(raw({
    key: { remoteJid: GROUP, participant: THIAGO, id: 'M6', fromMe: false },
    message: {
      extendedTextMessage: {
        text: 'feito',
        contextInfo: { stanzaId: 'M0', participant: ME, quotedMessage: { conversation: 'sobe o layout?' } },
      },
    },
  }), directory)
  assert.equal(reply?.mentionsMe, true)
  assert.deepEqual(reply?.quoted, { id: 'M0', senderName: 'Você', text: 'sobe o layout?' })

  const other = convertMessage(raw({
    key: { remoteJid: GROUP, participant: THIAGO, id: 'M7', fromMe: false },
    message: { extendedTextMessage: { text: '@Ana separa as caixas', contextInfo: { mentionedJid: [ANA] } } },
  }), directory)
  assert.equal(other?.mentionsMe, false)
})

test('mensagem minha sai com remetente "Você"', () => {
  const mine = convertMessage(raw({ key: { remoteJid: ANA, id: 'M8', fromMe: true }, message: { conversation: 'mando sim' } }), directory)
  assert.equal(mine?.sender, ME)
  assert.equal(mine?.senderName, 'Você')
  assert.equal(mine?.mentionsMe, false)
})

test('mensagem minha antes de eu saber quem sou não sai', () => {
  const unknown: Directory = { ...directory, me: () => ({ pn: null, lid: null }) }
  const mine = convertMessage(raw({ key: { remoteJid: ANA, id: 'M8b', fromMe: true }, message: { conversation: 'mando sim' } }), unknown)
  assert.equal(mine, null)
})

test('aviso do Baileys sai sem telefone nem LID', () => {
  assert.equal(scrub('Invalid LID-PN mapping: 5511900000001@s.whatsapp.net, 222222222222222@lid'), 'Invalid LID-PN mapping: …@s.whatsapp.net, …@lid')
  assert.equal(scrub('timeout 408'), 'timeout 408')
})

test('anexos com legenda, documento e áudio', () => {
  const image = convertMessage(raw({
    key: { remoteJid: ANA, id: 'M9', fromMe: false },
    message: { imageMessage: { caption: 'arte nova', mimetype: 'image/jpeg', fileLength: 2048 } },
  }), directory)
  assert.equal(image?.text, 'arte nova')
  assert.deepEqual(image?.attachments, [{ type: 'image', mimeType: 'image/jpeg', fileName: null, size: 2048 }])

  const document = convertMessage(raw({
    key: { remoteJid: ANA, id: 'M10', fromMe: false },
    message: { documentWithCaptionMessage: { message: { documentMessage: { fileName: 'orcamento.pdf', mimetype: 'application/pdf', caption: 'segue' } } } },
  }), directory)
  assert.equal(document?.text, 'segue')
  assert.equal(document?.attachments[0]?.fileName, 'orcamento.pdf')

  const audio = convertMessage(raw({
    key: { remoteJid: ANA, id: 'M11', fromMe: false },
    message: { audioMessage: { mimetype: 'audio/ogg; codecs=opus', seconds: 12 } },
  }), directory)
  assert.equal(audio?.text, '')
  assert.equal(audio?.attachments[0]?.type, 'audio')
  assert.equal(audio?.audioPath, null)
})

test('mensagem efêmera ou de visualização única é aberta', () => {
  const message = convertMessage(raw({
    key: { remoteJid: ANA, id: 'M12', fromMe: false },
    message: { ephemeralMessage: { message: { extendedTextMessage: { text: 'até amanhã, ok?' } } } },
  }), directory)
  assert.equal(message?.text, 'até amanhã, ok?')
})

test('status, canais, reações, edições e avisos do protocolo ficam de fora', () => {
  const cases: WAMessage[] = [
    raw({ key: { remoteJid: 'status@broadcast', id: 'S1', participant: ANA }, message: { conversation: 'status' } }),
    raw({ key: { remoteJid: '1203630000@newsletter', id: 'S2' }, message: { conversation: 'canal' } }),
    raw({ key: { remoteJid: ANA, id: 'S3' }, message: { reactionMessage: { text: '👍', key: { id: 'M1' } } } }),
    raw({ key: { remoteJid: ANA, id: 'S4' }, message: { protocolMessage: { type: 0 } } }),
    raw({ key: { remoteJid: ANA, id: 'S5' }, message: {} }),
    raw({ key: { remoteJid: ANA, id: 'S6' } }),
    raw({ key: { id: 'S7' }, message: { conversation: 'sem conversa' } }),
  ]
  for (const item of cases) assert.equal(convertMessage(item, directory), null, item.key.id ?? '')
})

test('mensagem minha numa conversa sem nome não dá o meu nome de perfil à conversa', () => {
  const stranger = '5511900000003@s.whatsapp.net'
  const mine = convertMessage(raw({ key: { remoteJid: stranger, id: 'P1', fromMe: true }, pushName: 'Lucas', message: { conversation: 'oi' } }), directory)
  assert.equal(mine?.chatName, '+55 11 90000-0003')
  assert.equal(mine?.senderName, 'Você')
  const theirs = convertMessage(raw({ key: { remoteJid: stranger, id: 'P2', fromMe: false }, pushName: 'Carla', message: { conversation: 'oi' } }), directory)
  assert.equal(theirs?.chatName, 'Carla')
})

test('número sem nome vira telefone legível; LID sem telefone vira "contato"', () => {
  assert.equal(displayNumber('5511900000003@s.whatsapp.net'), '+55 11 90000-0003')
  assert.equal(displayNumber('14155550100@s.whatsapp.net'), '+14155550100')
  assert.equal(displayNumber('333@lid'), 'contato')
})

function message(id: string, chat: string, sentAt: string, extra: Partial<Message> = {}): Message {
  return {
    id, chat, chatName: chat === GROUP ? 'Grupo Produção' : 'Ana', isGroup: chat === GROUP, sender: ANA,
    senderName: 'Ana', text: 'texto', mentionsMe: false, quoted: null, attachments: [], audioPath: null, sentAt, ...extra,
  }
}

test('memória: lista conversas pela mais recente, busca sem acento e devolve o histórico em ordem', () => {
  const now = Date.parse('2026-12-02T15:00:00Z')
  const memory = new Memory({ days: 8, perChat: 3, total: 100 }, () => now)
  memory.upsertChat({ id: GROUP, name: 'Grupo Produção', isGroup: true, participantCount: 14 })
  assert.equal(memory.add(message('A1', ANA, '2026-12-02T12:00:00Z')), true)
  assert.equal(memory.add(message('A1', ANA, '2026-12-02T12:00:00Z')), false, 'repetida não é nova')
  memory.add(message('G1', GROUP, '2026-12-02T13:00:00Z'))
  memory.add(message('A0', ANA, '2026-12-02T09:00:00Z'))
  assert.equal(memory.add(message('VELHA', ANA, '2026-11-20T09:00:00Z')), false, 'fora da janela')

  assert.deepEqual(memory.listChats(null, 50).map((chat) => chat.id), [GROUP, ANA])
  assert.deepEqual(memory.listChats('producao', 50).map((chat) => chat.name), ['Grupo Produção'])
  assert.equal(memory.listChats(null, 50)[0]?.participantCount, 14)
  assert.deepEqual(memory.history(ANA, new Date('2026-12-02T00:00:00Z'), 200).map((item) => item.id), ['A0', 'A1'])
  assert.deepEqual(memory.history(ANA, new Date('2026-12-02T10:00:00Z'), 200).map((item) => item.id), ['A1'])

  for (const id of ['A2', 'A3', 'A4']) memory.add(message(id, ANA, `2026-12-02T14:0${id.at(-1)}:00Z`))
  assert.deepEqual(memory.history(ANA, new Date(0), 200).map((item) => item.id), ['A2', 'A3', 'A4'], 'limite por conversa')
  assert.deepEqual(memory.history(ANA, new Date(0), 2).map((item) => item.id), ['A3', 'A4'])

  memory.clear()
  assert.deepEqual(memory.listChats(null, 50), [])
})

test('memória: o teto geral tira as mensagens mais antigas de qualquer conversa', () => {
  const now = Date.parse('2026-12-02T15:00:00Z')
  const memory = new Memory({ days: 8, perChat: 50, total: 20 }, () => now)
  for (let index = 0; index < 30; index += 1) {
    const minute = String(index).padStart(2, '0')
    memory.add(message(`A${index}`, ANA, `2026-12-02T10:${minute}:00Z`))
    memory.add(message(`G${index}`, GROUP, `2026-12-02T11:${minute}:00Z`))
  }
  assert.ok(memory.size <= 20, `ficou com ${memory.size}`)
  const kept = memory.history(GROUP, new Date(0), 200).map((item) => item.id)
  assert.equal(kept.at(-1), 'G29', 'a mais recente fica')
  // Uma mensagem tirada pode voltar a entrar (não fica marcada como vista para sempre).
  assert.equal(memory.history(ANA, new Date(0), 200).some((item) => item.id === 'A0'), false)
})

test('texto enorme é cortado', () => {
  const converted = convertMessage(raw({ key: { remoteJid: ANA, id: 'L1', fromMe: false }, message: { conversation: 'a'.repeat(10_000) } }), directory)
  assert.equal(converted?.text.length, 4_000)
})
