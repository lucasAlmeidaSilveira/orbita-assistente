// Mensagem do Baileys → `Message` do contrato. Função pura: nomes e o mapa LID → telefone
// chegam pelo `Directory`, para dar para testar com mensagens de fixture.
import {
  isJidGroup,
  isJidNewsletter,
  isJidStatusBroadcast,
  isLidUser,
  isPnUser,
  jidNormalizedUser,
  normalizeMessageContent,
  toNumber,
  type proto,
  type WAMessage,
} from 'baileys'
import type { Attachment, Message } from './protocol.ts'

export interface Directory {
  /** Meu JID de telefone (`5511…@s.whatsapp.net`) e, se houver, o LID. */
  me(): { pn: string | null; lid: string | null }
  /** Telefone de um LID, se o WhatsApp já informou. */
  phoneOf(lid: string): string | null
  /** Nome salvo, nome público ou assunto do grupo. */
  nameOf(jid: string): string | null
}

/** Prefere o JID de telefone ao LID, para o filtro do Mac comparar sempre a mesma coisa. */
export function preferPhone(jid: string | null | undefined, alt: string | null | undefined, directory: Directory): string | null {
  const candidates = [jid, alt].filter((value): value is string => typeof value === 'string' && value !== '')
  for (const candidate of candidates) {
    if (isPnUser(candidate) || isJidGroup(candidate)) return jidNormalizedUser(candidate)
  }
  for (const candidate of candidates) {
    if (isLidUser(candidate)) {
      const lid = jidNormalizedUser(candidate)
      return directory.phoneOf(lid) ?? lid
    }
  }
  return candidates[0] ? jidNormalizedUser(candidates[0]) : null
}

/** `null` para o que não é mensagem de gente: status, canais, reações, edições, avisos do protocolo. */
export function convertMessage(raw: WAMessage, directory: Directory): Message | null {
  const key = raw.key
  const remote = key.remoteJid
  if (!remote || !key.id) return null
  if (isJidStatusBroadcast(remote) || isJidNewsletter(remote) || remote.endsWith('@broadcast')) return null

  const content = normalizeMessageContent(raw.message)
  if (!content || content.reactionMessage || content.protocolMessage || content.editedMessage || content.pollUpdateMessage) {
    return null
  }

  const text = textOf(content)
  const attachments = attachmentsOf(content)
  if (text === '' && attachments.length === 0) return null

  const chat = preferPhone(remote, key.remoteJidAlt, directory)
  if (!chat) return null
  const isGroup = isJidGroup(chat) === true
  const me = directory.me()

  let sender: string
  if (key.fromMe) {
    // Sem saber quem sou eu, o Mac não teria como separar esta mensagem das recebidas: fica de fora.
    const mine = me.pn ?? me.lid
    if (!mine) return null
    sender = mine
  } else if (isGroup) {
    sender = preferPhone(key.participant, key.participantAlt, directory) ?? 'desconhecido'
  } else {
    sender = chat
  }

  const context = contextOf(content)
  const mine = new Set([me.pn, me.lid].filter((value): value is string => value !== null))
  const isMine = (jid: string | null | undefined) => {
    if (!jid) return false
    const normalized = preferPhone(jid, null, directory)
    return mine.has(jidNormalizedUser(jid)) || (normalized !== null && mine.has(normalized))
  }
  // Menção por @ ou resposta a uma mensagem minha: as duas são dirigidas a mim.
  const mentionsMe = !key.fromMe && ((context?.mentionedJid ?? []).some(isMine) || isMine(context?.participant))

  const sentAt = new Date(toNumber(raw.messageTimestamp ?? 0) * 1000)

  return {
    id: key.id,
    chat,
    // Numa mensagem minha o nome do perfil é o meu, não o da outra pessoa da conversa.
    chatName: directory.nameOf(chat) ?? (isGroup ? 'Grupo' : (!key.fromMe && raw.pushName) || displayNumber(chat)),
    isGroup,
    sender,
    senderName: key.fromMe ? 'Você' : directory.nameOf(sender) ?? raw.pushName ?? displayNumber(sender),
    text,
    mentionsMe,
    quoted: quotedOf(context, directory),
    attachments,
    audioPath: null,
    sentAt: sentAt.toISOString(),
  }
}

/** Texto maior que isto é cortado: segura a memória do bridge e o banco do Helper. */
export const MAX_TEXT = 4_000

function textOf(content: proto.IMessage): string {
  return (
    content.conversation ??
    content.extendedTextMessage?.text ??
    content.imageMessage?.caption ??
    content.videoMessage?.caption ??
    content.documentMessage?.caption ??
    content.pollCreationMessage?.name ??
    content.pollCreationMessageV3?.name ??
    content.locationMessage?.name ??
    content.contactMessage?.displayName ??
    ''
  )
    .trim()
    .slice(0, MAX_TEXT)
}

function attachmentsOf(content: proto.IMessage): Attachment[] {
  const size = (length: unknown) => (length === null || length === undefined ? null : toNumber(length as number))
  const list: Attachment[] = []
  if (content.imageMessage) {
    list.push({ type: 'image', mimeType: content.imageMessage.mimetype ?? null, fileName: null, size: size(content.imageMessage.fileLength) })
  }
  if (content.videoMessage) {
    list.push({ type: 'video', mimeType: content.videoMessage.mimetype ?? null, fileName: null, size: size(content.videoMessage.fileLength) })
  }
  if (content.ptvMessage) {
    list.push({ type: 'video', mimeType: content.ptvMessage.mimetype ?? null, fileName: null, size: size(content.ptvMessage.fileLength) })
  }
  if (content.audioMessage) {
    list.push({ type: 'audio', mimeType: content.audioMessage.mimetype ?? null, fileName: null, size: size(content.audioMessage.fileLength) })
  }
  if (content.documentMessage) {
    const document = content.documentMessage
    list.push({ type: 'document', mimeType: document.mimetype ?? null, fileName: document.fileName ?? null, size: size(document.fileLength) })
  }
  if (content.stickerMessage) {
    list.push({ type: 'sticker', mimeType: content.stickerMessage.mimetype ?? null, fileName: null, size: size(content.stickerMessage.fileLength) })
  }
  if (content.locationMessage || content.liveLocationMessage) {
    list.push({ type: 'location', mimeType: null, fileName: null, size: null })
  }
  if (content.contactMessage || content.contactsArrayMessage) {
    list.push({ type: 'contact', mimeType: null, fileName: null, size: null })
  }
  return list
}

function contextOf(content: proto.IMessage): proto.IContextInfo | null | undefined {
  return (
    content.extendedTextMessage?.contextInfo ??
    content.imageMessage?.contextInfo ??
    content.videoMessage?.contextInfo ??
    content.documentMessage?.contextInfo ??
    content.audioMessage?.contextInfo ??
    content.stickerMessage?.contextInfo
  )
}

function quotedOf(context: proto.IContextInfo | null | undefined, directory: Directory): Message['quoted'] {
  if (!context?.stanzaId || !context.quotedMessage) return null
  const quoted = normalizeMessageContent(context.quotedMessage)
  const author = preferPhone(context.participant, null, directory)
  const me = directory.me()
  const isMe = author !== null && (author === me.pn || author === me.lid)
  return {
    id: context.stanzaId,
    senderName: isMe ? 'Você' : (author && directory.nameOf(author)) ?? (author ? displayNumber(author) : 'desconhecido'),
    text: quoted ? textOf(quoted) : '',
  }
}

/** "+55 11 90000-0001" a partir do JID; LID sem telefone conhecido vira "contato". */
export function displayNumber(jid: string): string {
  if (!isPnUser(jid)) return 'contato'
  const digits = jid.split('@')[0]!.split(':')[0]!
  if (digits.startsWith('55') && digits.length >= 12) {
    const area = digits.slice(2, 4)
    const local = digits.slice(4)
    return `+55 ${area} ${local.slice(0, local.length - 4)}-${local.slice(-4)}`
  }
  return `+${digits}`
}
