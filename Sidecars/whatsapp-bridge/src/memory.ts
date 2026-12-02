// Conversas e mensagens recentes, só em memória. Atende `listChats` e `history`;
// nada daqui vai para disco. Some quando o processo termina ou a sessão é apagada.
import type { ChatSummary, Message } from './protocol.ts'

const DAY = 24 * 60 * 60 * 1000

export type MemoryLimits = { days: number; perChat: number }

type ChatEntry = {
  id: string
  name: string | null
  isGroup: boolean
  participantCount: number | null
  lastMessageAt: number | null
}

export class Memory {
  private readonly limits: MemoryLimits
  private readonly chats = new Map<string, ChatEntry>()
  private readonly messages = new Map<string, Message[]>()
  private readonly seen = new Set<string>()
  private readonly now: () => number

  constructor(limits: MemoryLimits = { days: 8, perChat: 400 }, now: () => number = Date.now) {
    this.limits = limits
    this.now = now
  }

  /** Conversa vista no WhatsApp (sincronização, grupo, contato). Não apaga o que já se sabe. */
  upsertChat(chat: { id: string; name?: string | null; isGroup: boolean; participantCount?: number | null; lastMessageAt?: number | null }): void {
    const current = this.chats.get(chat.id)
    this.chats.set(chat.id, {
      id: chat.id,
      isGroup: chat.isGroup,
      name: chat.name ?? current?.name ?? null,
      participantCount: chat.participantCount ?? current?.participantCount ?? null,
      lastMessageAt: Math.max(chat.lastMessageAt ?? 0, current?.lastMessageAt ?? 0) || null,
    })
  }

  nameOf(id: string): string | null {
    return this.chats.get(id)?.name ?? null
  }

  /** Guarda a mensagem. Devolve `false` se ela já estava (não deve ser notificada de novo). */
  add(message: Message): boolean {
    const key = `${message.chat}|${message.id}`
    if (this.seen.has(key)) return false
    const sentAt = Date.parse(message.sentAt)
    if (sentAt < this.now() - this.limits.days * DAY) return false
    this.seen.add(key)

    this.upsertChat({ id: message.chat, name: message.chatName, isGroup: message.isGroup, lastMessageAt: sentAt })
    const list = this.messages.get(message.chat) ?? []
    list.push(message)
    list.sort((a, b) => Date.parse(a.sentAt) - Date.parse(b.sentAt))
    while (list.length > this.limits.perChat) {
      const dropped = list.shift()!
      this.seen.delete(`${dropped.chat}|${dropped.id}`)
    }
    this.messages.set(message.chat, list)
    return true
  }

  listChats(query: string | null, limit: number): ChatSummary[] {
    const needle = query ? fold(query) : null
    return [...this.chats.values()]
      .filter((chat) => chat.name !== null || chat.lastMessageAt !== null)
      .filter((chat) => needle === null || fold(chat.name ?? '').includes(needle) || chat.id.includes(needle))
      .sort((a, b) => (b.lastMessageAt ?? 0) - (a.lastMessageAt ?? 0) || (a.name ?? '').localeCompare(b.name ?? ''))
      .slice(0, limit)
      .map((chat) => ({
        id: chat.id,
        name: chat.name ?? chat.id.split('@')[0]!,
        isGroup: chat.isGroup,
        participantCount: chat.participantCount,
        lastMessageAt: chat.lastMessageAt === null ? null : new Date(chat.lastMessageAt).toISOString(),
      }))
  }

  /** Mensagens da conversa desde `since`, em ordem, as mais recentes quando passa do limite. */
  history(chat: string, since: Date, limit: number): Message[] {
    const list = (this.messages.get(chat) ?? []).filter((message) => Date.parse(message.sentAt) >= since.getTime())
    return list.slice(-limit)
  }

  /** Tira o que passou da janela de dias. */
  prune(): void {
    const cutoff = this.now() - this.limits.days * DAY
    for (const [chat, list] of this.messages) {
      const kept = list.filter((message) => Date.parse(message.sentAt) >= cutoff)
      for (const message of list) {
        if (Date.parse(message.sentAt) < cutoff) this.seen.delete(`${message.chat}|${message.id}`)
      }
      if (kept.length === 0) this.messages.delete(chat)
      else this.messages.set(chat, kept)
    }
  }

  clear(): void {
    this.chats.clear()
    this.messages.clear()
    this.seen.clear()
  }
}

function fold(text: string): string {
  return text.normalize('NFD').replace(/\p{Diacritic}/gu, '').toLowerCase()
}
