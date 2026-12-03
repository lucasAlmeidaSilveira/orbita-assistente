// O WhatsApp de verdade, pelo Baileys, como dispositivo vinculado e só para leitura.
// Do socket usamos apenas eventos, o próprio usuário, a lista de grupos e o encerramento.
import {
  Browsers,
  DisconnectReason,
  fetchLatestWaWebVersion,
  isJidGroup,
  isLidUser,
  isPnUser,
  jidDecode,
  jidNormalizedUser,
  makeWASocket,
  normalizeMessageContent,
  toNumber,
  downloadContentFromMessage,
  type GroupMetadata,
  type WAMessage,
  type WASocket,
} from 'baileys'
import { AudioShelf, saveAudio, type AudioRef } from './audio.ts'
import { convertMessage, preferPhone, type Directory } from './convert.ts'
import { log, quietLogger } from './log.ts'
import { Memory } from './memory.ts'
import type { Backend, ChatSummary, ConnectionState, Message, Notify, Status } from './protocol.ts'
import { ErrorCode, RpcError } from './rpc.ts'
import { openSession, type Session } from './session.ts'
import { Vault } from './vault.ts'

const RETRY_BASE_MS = 2_000
const RETRY_MAX_MS = 5 * 60_000
const PRUNE_EVERY_MS = 60 * 60_000

export class WhatsAppBackend implements Backend {
  private readonly key: Buffer | null
  private readonly notify: Notify
  private readonly memory = new Memory()
  private readonly audios = new AudioShelf()
  private readonly names = new Map<string, string>()
  private readonly lidToPhone = new Map<string, string>()

  private socket: WASocket | null = null
  private vault: Vault | null = null
  private sessionDir: string | null = null
  private state: ConnectionState = 'disconnected'
  private me: { pn: string | null; lid: string | null } = { pn: null, lid: null }
  private lastSyncAt: Date | null = null
  private wanted = false
  private attempt = 0
  private retry: NodeJS.Timeout | null = null
  private pending: Promise<void> = Promise.resolve()
  private generation = 0

  constructor(key: Buffer | null, notify: Notify) {
    this.key = key
    this.notify = notify
    setInterval(() => this.memory.prune(), PRUNE_EVERY_MS).unref()
  }

  status(): Status {
    return {
      state: this.state,
      me: this.me.pn,
      lastSyncAt: this.lastSyncAt?.toISOString() ?? null,
    }
  }

  async connect(sessionDir: string): Promise<void> {
    if (!this.key) throw new RpcError(ErrorCode.application, 'Falta a chave da sessão (ORBITA_SESSION_KEY).')
    if (this.wanted && this.sessionDir === sessionDir && this.state !== 'disconnected') return
    if (this.sessionDir !== null && this.sessionDir !== sessionDir) await this.close()
    this.wanted = true
    this.sessionDir = sessionDir
    this.vault = new Vault(sessionDir, this.key)
    this.attempt = 0
    await this.start()
  }

  async disconnect(wipeSession: boolean): Promise<void> {
    this.wanted = false
    this.clearRetry()
    const socket = this.socket
    if (wipeSession && socket && this.state === 'connected') {
      // Tira o dispositivo da lista do telefone, além de apagar a sessão daqui.
      await socket.logout().catch(() => {})
    }
    await this.close()
    if (wipeSession) {
      await this.vault?.wipe()
      this.memory.clear()
      this.audios.clear()
      this.names.clear()
      this.lidToPhone.clear()
      this.lastSyncAt = null
      this.me = { pn: null, lid: null }
    }
    this.setState('disconnected')
  }

  listChats(query: string | null, limit: number): ChatSummary[] {
    return this.memory.listChats(query, limit)
  }

  history(chat: string, since: Date, limit: number): Message[] {
    return this.memory.history(chat, since, limit)
  }

  audio(chat: string, id: string, dir: string): Promise<string> {
    const ref = this.audios.get(chat, id)
    if (!ref) throw new RpcError(ErrorCode.application, 'Áudio não encontrado: só os recentes podem ser baixados.')
    // Um GET na rede de mídia do WhatsApp, decifrado aqui. Nada passa pelo socket.
    return saveAudio(ref, dir, (media) => downloadContentFromMessage(media, 'audio'))
  }

  // MARK: Socket

  private async start(): Promise<void> {
    const vault = this.vault
    if (!vault || !this.wanted) return
    const generation = ++this.generation
    this.setState('connecting')

    const session = await openSession(vault)
    const version = await fetchLatestWaWebVersion().then((result) => result.version).catch(() => undefined)
    if (generation !== this.generation || !this.wanted) return

    const socket = makeWASocket({
      auth: session.state,
      logger: quietLogger(),
      browser: Browsers.macOS('Desktop'),
      ...(version ? { version } : {}),
      // Somente leitura: não aparece "online", não baixa o histórico inteiro.
      markOnlineOnConnect: false,
      syncFullHistory: false,
      emitOwnEvents: false,
      fireInitQueries: true,
      generateHighQualityLinkPreview: false,
      getMessage: async () => undefined,
    })
    this.socket = socket
    const current = () => generation === this.generation

    socket.ev.on('creds.update', () => {
      void session.saveCreds().catch(() => log('não consegui gravar as credenciais'))
    })

    socket.ev.on('connection.update', (update) => {
      if (!current()) return
      if (update.qr) {
        this.setState('waitingForQR')
        this.notify('qr', { code: update.qr })
      }
      if (update.connection === 'connecting' && this.state !== 'waitingForQR') this.setState('connecting')
      if (update.connection === 'open') {
        this.attempt = 0
        this.adoptMe(socket)
        this.touch()
        this.setState('connected')
        void this.loadGroups(socket, current)
      }
      if (update.connection === 'close') {
        const code = statusCode(update.lastDisconnect?.error)
        this.socket = null
        void this.closed(code, session.isRegistered())
      }
    })

    socket.ev.on('messaging-history.set', ({ chats, contacts, messages, lidPnMappings }) => {
      if (!current()) return
      for (const mapping of lidPnMappings ?? []) this.rememberMapping(mapping.lid, mapping.pn)
      for (const contact of contacts) this.rememberContact(contact)
      for (const chat of chats) {
        if (!chat.id) continue
        const id = preferPhone(chat.id, null, this.directory)
        if (!id) continue
        const name = chat.name ?? undefined
        if (name) this.names.set(id, name)
        this.memory.upsertChat({
          id,
          name: name ?? this.names.get(id) ?? null,
          isGroup: isJidGroup(id) === true,
          lastMessageAt: chat.conversationTimestamp ? Number(chat.conversationTimestamp) * 1000 : null,
        })
      }
      // Histórico entra só na memória: serve à prévia e ao contexto, não vira decisão.
      this.enqueue(socket, session, messages, false)
      this.touch()
    })

    socket.ev.on('messages.upsert', ({ messages, type }) => {
      if (!current()) return
      this.enqueue(socket, session, messages, type === 'notify')
      this.touch()
    })

    socket.ev.on('contacts.upsert', (contacts) => contacts.forEach((contact) => this.rememberContact(contact)))
    socket.ev.on('contacts.update', (contacts) => contacts.forEach((contact) => this.rememberContact(contact)))
    socket.ev.on('lid-mapping.update', ({ lid, pn }) => this.rememberMapping(lid, pn))
    socket.ev.on('groups.upsert', (groups) => groups.forEach((group) => this.rememberGroup(group)))
    socket.ev.on('groups.update', (groups) => {
      for (const group of groups) {
        if (group.id && group.subject) this.rememberGroup({ ...group, id: group.id, subject: group.subject } as GroupMetadata)
      }
    })
  }

  private async closed(code: number | undefined, registered: boolean): Promise<void> {
    if (!this.wanted) return
    if (code === DisconnectReason.loggedOut) {
      // O telefone tirou este dispositivo: a sessão não vale mais.
      log('sessão encerrada pelo telefone')
      this.wanted = false
      await this.vault?.wipe()
      this.memory.clear()
      this.audios.clear()
      this.me = { pn: null, lid: null }
      this.setState('disconnected')
      return
    }
    if (code === DisconnectReason.restartRequired) {
      // Acontece logo depois de ler o QR.
      await this.start()
      return
    }
    if (!registered) {
      // O QR expirou sem ninguém ler: volta a desconectado e espera um novo "Conectar".
      log('QR expirou')
      this.wanted = false
      this.setState('disconnected')
      return
    }
    const delay = Math.min(RETRY_BASE_MS * 2 ** this.attempt, RETRY_MAX_MS)
    this.attempt += 1
    log(`conexão caiu (${code ?? 'sem código'}); nova tentativa em ${Math.round(delay / 1000)} s`)
    this.setState('connecting')
    this.clearRetry()
    this.retry = setTimeout(() => void this.start(), delay)
  }

  private async close(): Promise<void> {
    this.generation += 1
    this.clearRetry()
    const socket = this.socket
    this.socket = null
    if (socket) await socket.end(undefined).catch(() => {})
  }

  private clearRetry(): void {
    if (this.retry) clearTimeout(this.retry)
    this.retry = null
  }

  // MARK: Dados

  private readonly directory: Directory = {
    me: () => this.me,
    phoneOf: (lid) => this.lidToPhone.get(lid) ?? null,
    nameOf: (jid) => this.names.get(jid) ?? this.memory.nameOf(jid),
  }

  /** Um lote por vez, na ordem em que chegou: resolver um LID é assíncrono e não pode embaralhar a conversa. */
  private enqueue(socket: WASocket, session: Session, messages: WAMessage[], live: boolean): void {
    this.pending = this.pending
      .then(async () => {
        for (const raw of messages) {
          await this.resolveSender(session, raw)
          if (this.socket === socket) this.ingest(raw, live)
        }
      })
      .catch(() => log('não consegui ler um lote de mensagens'))
  }

  /**
   * Remetente que veio só com o LID: procura o telefone no mapa que a sessão guarda (consulta local,
   * sem rede). O filtro do Mac compara telefones; sem isto um "Nunca ler" podia não casar.
   */
  private async resolveSender(session: Session, raw: WAMessage): Promise<void> {
    const key = raw.key
    const candidates: [string | null | undefined, string | null | undefined][] = [
      [key.participant, key.participantAlt],
      [key.remoteJid, key.remoteJidAlt],
    ]
    for (const [jid, alt] of candidates) {
      if (!jid || !isLidUser(jid) || (alt && isPnUser(alt))) continue
      const lid = jidNormalizedUser(jid)
      if (this.lidToPhone.has(lid)) continue
      const user = jidDecode(lid)?.user
      if (!user) continue
      try {
        const phone = await session.phoneOfLid(user)
        if (phone) this.rememberMapping(lid, `${phone}@s.whatsapp.net`)
      } catch {
        // Sem mapa: a mensagem segue com o LID.
      }
    }
  }

  private ingest(raw: WAMessage, live: boolean): void {
    const message = convertMessage(raw, this.directory)
    if (!message) return
    if (!message.isGroup && raw.pushName && !raw.key.fromMe && !this.names.has(message.sender)) {
      this.names.set(message.sender, raw.pushName)
    }
    const isNew = this.memory.add(message)
    if (!live || !isNew) return
    // Só mensagem nova pode ser transcrita: o histórico não guarda como baixar.
    const audio = audioRef(raw)
    if (audio) this.audios.put(message.chat, message.id, audio)
    this.notify('message', message)
  }

  private adoptMe(socket: WASocket): void {
    const user = socket.user
    if (!user) return
    this.me = {
      pn: user.id ? jidNormalizedUser(user.id) : null,
      lid: user.lid ? jidNormalizedUser(user.lid) : null,
    }
    if (this.me.lid && this.me.pn) this.lidToPhone.set(this.me.lid, this.me.pn)
  }

  private async loadGroups(socket: WASocket, current: () => boolean): Promise<void> {
    try {
      const groups = await socket.groupFetchAllParticipating()
      if (current()) Object.values(groups).forEach((group) => this.rememberGroup(group))
    } catch {
      log('não consegui listar os grupos')
    }
  }

  private rememberGroup(group: GroupMetadata): void {
    this.names.set(group.id, group.subject)
    for (const participant of group.participants ?? []) {
      if (participant.lid && participant.phoneNumber) this.rememberMapping(participant.lid, participant.phoneNumber)
    }
    this.memory.upsertChat({
      id: group.id,
      name: group.subject,
      isGroup: true,
      participantCount: group.size ?? group.participants?.length ?? null,
    })
  }

  private rememberContact(contact: { id?: string; lid?: string; phoneNumber?: string; name?: string; notify?: string }): void {
    if (contact.lid && contact.phoneNumber) this.rememberMapping(contact.lid, contact.phoneNumber)
    const name = contact.name ?? contact.notify
    const id = contact.id ? preferPhone(contact.id, contact.phoneNumber, this.directory) : null
    if (!id || !name) return
    this.names.set(id, name)
    if (contact.name) this.memory.upsertChat({ id, name, isGroup: false })
  }

  private rememberMapping(lid: string, pn: string): void {
    this.lidToPhone.set(jidNormalizedUser(lid), jidNormalizedUser(pn))
  }

  private touch(): void {
    this.lastSyncAt = new Date()
  }

  private setState(state: ConnectionState): void {
    if (this.state === state) return
    this.state = state
    this.notify('status', this.status())
  }
}

/** O que é preciso para baixar o áudio depois, se a mensagem for um. */
function audioRef(raw: WAMessage): AudioRef | null {
  const audio = normalizeMessageContent(raw.message)?.audioMessage
  if (!audio?.mediaKey || (!audio.url && !audio.directPath)) return null
  return {
    media: { url: audio.url, directPath: audio.directPath, mediaKey: audio.mediaKey },
    mimeType: audio.mimetype ?? null,
    seconds: audio.seconds ?? null,
    size: audio.fileLength == null ? null : toNumber(audio.fileLength),
  }
}

function statusCode(error: unknown): number | undefined {
  const output = (error as { output?: { statusCode?: unknown } } | undefined)?.output
  return typeof output?.statusCode === 'number' ? output.statusCode : undefined
}
