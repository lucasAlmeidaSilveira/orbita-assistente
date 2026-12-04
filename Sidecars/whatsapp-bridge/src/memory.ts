// Conversas e mensagens recentes, só em memória. Atende `listChats` e `history`;
// nada daqui vai para disco. Some quando o processo termina ou a sessão é apagada.
// O nome das conversas diretas vem da agenda (`agenda.ts`), que sobrevive ao reinício.
import type { People } from './agenda.ts'
import type { ChatSummary, Message } from './protocol.ts'

const DAY = 24 * 60 * 60 * 1000

/** Tetos de memória: o bridge nunca guarda mais que isto, por mais conversas que a conta tenha. */
export type MemoryLimits = { days: number; perChat: number; total: number }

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
  private count = 0
  private readonly now: () => number

  constructor(limits: MemoryLimits = { days: 8, perChat: 300, total: 10_000 }, now: () => number = Date.now) {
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
    this.count += 1
    while (list.length > this.limits.perChat) this.drop(list)
    this.messages.set(message.chat, list)
    if (this.count > this.limits.total) this.evict()
    return true
  }

  private drop(list: Message[]): void {
    const dropped = list.shift()
    if (!dropped) return
    this.seen.delete(`${dropped.chat}|${dropped.id}`)
    this.count -= 1
  }

  /** Passou do teto geral: saem as mensagens mais antigas, de qualquer conversa, com folga de 10%. */
  private evict(): void {
    const target = Math.floor(this.limits.total * 0.9)
    const oldestFirst = [...this.messages.values()]
      .filter((list) => list.length > 0)
      .sort((a, b) => Date.parse(a[0]!.sentAt) - Date.parse(b[0]!.sentAt))
    while (this.count > target) {
      let removed = false
      for (const list of oldestFirst) {
        if (this.count <= target) break
        if (list.length === 0) continue
        this.drop(list)
        removed = true
      }
      if (!removed) break
    }
    for (const [chat, list] of this.messages) {
      if (list.length === 0) this.messages.delete(chat)
    }
  }

  get size(): number {
    return this.count
  }

  /**
   * As conversas para escolher: as que têm mensagem ou nome aqui, mais as pessoas da agenda (salvas no
   * telefone ou com conversa direta), mesmo sem mensagem recente. Primeiro as mais recentes, depois
   * por nome. A busca acha pelo nome salvo, pelo do perfil ou pelo assunto (sem acento, palavras em
   * qualquer ordem) e pelos dígitos do número.
   */
  listChats(query: string | null, limit: number, people: People = nobody): ChatSummary[] {
    const rows = new Map<string, ChatEntry>(this.chats)
    for (const id of people.listed()) {
      if (!rows.has(id)) rows.set(id, { id, name: null, isGroup: false, participantCount: null, lastMessageAt: null })
    }
    const search = query === null ? null : searchOf(query)
    return [...rows.values()]
      .map((chat) => {
        const names = chat.isGroup ? [chat.name] : [...people.namesOf(chat.id), chat.name]
        const known = names.filter((name): name is string => name !== null)
        return { chat, name: known[0] ?? null, known }
      })
      .filter(({ chat, name }) => name !== null || chat.lastMessageAt !== null)
      .filter(({ chat, known }) => search === null || search(chat.id, known))
      .sort((a, b) => (b.chat.lastMessageAt ?? 0) - (a.chat.lastMessageAt ?? 0) || (a.name ?? '').localeCompare(b.name ?? ''))
      .slice(0, limit)
      .map(({ chat, name }) => ({
        id: chat.id,
        name: name ?? chat.id.split('@')[0]!,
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
      this.count -= list.length - kept.length
      if (kept.length === 0) this.messages.delete(chat)
      else this.messages.set(chat, kept)
    }
  }

  clear(): void {
    this.chats.clear()
    this.messages.clear()
    this.seen.clear()
    this.count = 0
  }
}

const nobody: People = { nameOf: () => null, namesOf: () => [], listed: () => [] }

/**
 * A busca da lista: todas as palavras num mesmo nome ("guido propria" acha "Guido Arte Própria"),
 * ou, numa busca só de número (sem letras) com 4 dígitos ou mais, o número. "Formatura 2024" é
 * nome: não acha quem tem 2024 no telefone. Busca vazia acha tudo.
 */
function searchOf(query: string): (id: string, names: string[]) => boolean {
  const words = fold(query).split(/\s+/).filter((word) => word !== '')
  const digits = /\p{L}/u.test(query) ? '' : query.replace(/\D/g, '')
  return (id, names) => {
    if (words.length === 0) return true
    if (digits.length >= 4 && id.split('@')[0]!.includes(digits)) return true
    return names.some((name) => {
      const folded = fold(name)
      return words.every((word) => folded.includes(word))
    })
  }
}

function fold(text: string): string {
  return text.normalize('NFD').replace(/\p{Diacritic}/gu, '').toLowerCase()
}
