// O WhatsApp de verdade, pelo Baileys, como dispositivo vinculado e só para leitura.
// Do socket usamos apenas eventos, o próprio usuário, a lista de grupos, o pedido da agenda
// (leitura) e o encerramento. O pedido dos lotes do pendente (leitura) fica em `backlog.ts`.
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
  type Contact,
  type GroupMetadata,
  type WAMessage,
  type WASocket,
} from 'baileys'
import { Agenda } from './agenda.ts'
import { MediaShelf, saveMedia, type MediaRef } from './media.ts'
import { drainBacklog } from './backlog.ts'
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
/** Quanto esperar, depois de conectar, pelo aviso de que o pendente foi entregue antes de pedir a agenda. */
const AGENDA_WAIT_MS = 15_000
/** Prazo do pedido da agenda: sem resposta até lá, fica registrado no log. */
const AGENDA_DEADLINE_MS = 3 * 60_000
/** Pendente enviado há mais que isto chega só como contexto: uma volta depois de dias não vira uma rajada de decisões. */
export const PENDING_WINDOW_MS = 24 * 60 * 60_000

/**
 * De onde veio a mensagem: `live`, chegou com o bridge conectado; `pending`, chegou com ele fora do
 * ar e veio na entrega do pendente ao conectar; `history`, a sincronização do histórico.
 */
export type Origin = 'live' | 'pending' | 'history'

export class WhatsAppBackend implements Backend {
  private readonly key: Buffer | null
  private readonly notify: Notify
  private readonly memory = new Memory()
  private readonly audios = new MediaShelf()
  private readonly images = new MediaShelf()
  private readonly agenda: Agenda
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
  /** A cópia dos contatos já foi pedida neste processo: uma conta sem contato salvo não pede de novo a cada reconexão. */
  private agendaRequested = false

  constructor(key: Buffer | null, notify: Notify, agenda: Agenda = new Agenda()) {
    this.key = key
    this.notify = notify
    this.agenda = agenda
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
    await this.vault.open()
    await this.agenda.open(this.vault)
    log(`agenda: ${this.agenda.savedCount} nomes salvos de ${this.agenda.size} pessoas`)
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
      this.agenda.forget()
      await this.vault?.wipe()
      this.memory.clear()
      this.audios.clear()
      this.images.clear()
      this.lidToPhone.clear()
      this.lastSyncAt = null
      this.me = { pn: null, lid: null }
    } else {
      await this.agenda.flush()
    }
    this.setState('disconnected')
  }

  listChats(query: string | null, limit: number): ChatSummary[] {
    return this.memory.listChats(query, limit, this.agenda)
  }

  history(chat: string, since: Date, limit: number): Message[] {
    return this.memory.history(chat, since, limit)
  }

  audio(chat: string, id: string, dir: string): Promise<string> {
    const ref = this.audios.get(chat, id)
    if (!ref) throw new RpcError(ErrorCode.application, 'Áudio não encontrado: só os recentes podem ser baixados.')
    // Um GET na rede de mídia do WhatsApp, decifrado aqui. Nada passa pelo socket.
    return saveMedia('audio', ref, dir, (media) => downloadContentFromMessage(media, 'audio'))
  }

  image(chat: string, id: string, dir: string): Promise<string> {
    const ref = this.images.get(chat, id)
    if (!ref) throw new RpcError(ErrorCode.application, 'Imagem não encontrada: só as recentes podem ser baixadas.')
    // Como no áudio: um GET na rede de mídia, decifrado aqui, sem nada passar pelo socket.
    return saveMedia('image', ref, dir, (media) => downloadContentFromMessage(media, 'image'))
  }

  // MARK: Socket

  private async start(): Promise<void> {
    const vault = this.vault
    if (!vault || !this.wanted) return
    const generation = ++this.generation
    this.setState('connecting')

    const session = await openSession(vault)
    // Sessão antiga sem agenda (ela chega só depois do QR e, antes, ficava só na memória): a versão
    // guardada dos contatos sai, para o pedido depois de conectar trazer a cópia inteira.
    let recoverAgenda = !this.agendaRequested && needsAgenda(session, this.agenda)
    if (recoverAgenda) await session.forgetContactsVersion()
    const askAgenda = () => {
      if (!recoverAgenda || !current()) return
      recoverAgenda = false
      this.agendaRequested = true
      void this.recoverAgenda(socket, current)
    }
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
    // O Baileys pede só o primeiro lote do pendente; os seguintes, até o fim, são pedidos lá.
    drainBacklog(socket, { isCurrent: () => current() && this.socket === socket, log })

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
        // O WhatsApp nem sempre avisa que terminou de entregar o pendente (o Baileys espera 30 s e
        // desiste): sem o aviso, a agenda é pedida assim mesmo, pouco depois de conectar.
        if (recoverAgenda) setTimeout(askAgenda, AGENDA_WAIT_MS).unref()
      }
      // Com o aviso, o Baileys já está em dia: é a hora de pedir. Um pedido só, o que vier antes.
      if (update.receivedPendingNotifications) askAgenda()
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
        const isGroup = isJidGroup(id) === true
        // Canais, status e listas de transmissão não são conversa para escutar.
        if (!isGroup && !isPerson(id)) continue
        if (!isGroup) this.agenda.learn(id, { direct: true })
        this.memory.upsertChat({
          id,
          name: isGroup ? chat.name ?? null : null,
          isGroup,
          lastMessageAt: chat.conversationTimestamp ? Number(chat.conversationTimestamp) * 1000 : null,
        })
      }
      // Histórico entra só na memória: serve à prévia e ao contexto, não vira decisão.
      this.enqueue(socket, session, messages, 'history')
      this.touch()
    })

    socket.ev.on('messages.upsert', ({ messages, type }) => {
      if (!current()) return
      // `append` de mensagem de gente é o pendente: o Baileys marca assim o que chega com `offline`.
      this.enqueue(socket, session, messages, type === 'notify' ? 'live' : 'pending')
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
      this.agenda.forget()
      await this.vault?.wipe()
      this.memory.clear()
      this.audios.clear()
      this.images.clear()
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
    // Pessoa pela agenda; grupo pelo assunto, que vem de novo a cada conexão.
    nameOf: (jid) => this.agenda.nameOf(jid) ?? (isJidGroup(jid) ? this.memory.nameOf(jid) : null),
  }

  /** Um lote por vez, na ordem em que chegou: resolver um LID é assíncrono e não pode embaralhar a conversa. */
  private enqueue(socket: WASocket, session: Session, messages: WAMessage[], origin: Origin): void {
    this.pending = this.pending
      .then(async () => {
        for (const raw of messages) {
          await this.resolveSender(session, raw)
          if (this.socket === socket) this.ingest(raw, origin)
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

  private ingest(raw: WAMessage, origin: Origin): void {
    const message = convertMessage(raw, this.directory)
    if (!message) return
    if (!message.isGroup) {
      // Numa mensagem minha o nome do perfil é o meu: não serve para a outra pessoa.
      const profile = raw.key.fromMe ? null : raw.pushName ?? raw.verifiedBizName ?? null
      this.agenda.learn(message.chat, { direct: true, profile })
    }
    const isNew = this.memory.add(message)
    if (!isNew || !notifies(origin, message.sentAt, Date.now())) return
    // Só a mensagem avisada pode ter o áudio ou a imagem baixados: o histórico não guarda como baixar.
    const audio = audioRef(raw)
    if (audio) this.audios.put(message.chat, message.id, audio)
    const image = imageRef(raw)
    if (image) this.images.put(message.chat, message.id, image)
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

  /** `name` é o nome salvo no telefone; `notify`, o do perfil. Grupo e canal não entram na agenda. */
  private rememberContact(contact: Partial<Contact>): void {
    if (contact.lid && contact.phoneNumber) this.rememberMapping(contact.lid, contact.phoneNumber)
    const id = contact.id ? preferPhone(contact.id, contact.phoneNumber, this.directory) : null
    if (!id || !isPerson(id)) return
    this.agenda.learn(id, { saved: contact.name, profile: contact.notify ?? contact.verifiedName })
  }

  private rememberMapping(lid: string, pn: string): void {
    const from = jidNormalizedUser(lid)
    const to = jidNormalizedUser(pn)
    this.lidToPhone.set(from, to)
    this.agenda.rekey(from, to)
  }

  /**
   * Pede ao WhatsApp a cópia inteira dos contatos, uma vez por processo, quando a sessão antiga não tem agenda.
   * É leitura: o mesmo pedido de logo depois do QR, sem mudar nada na conta nem no telefone.
   */
  private async recoverAgenda(socket: WASocket, current: () => boolean): Promise<void> {
    log('pedindo ao WhatsApp a cópia dos contatos')
    let timer: NodeJS.Timeout | undefined
    const deadline = new Promise<'prazo'>((resolve) => {
      timer = setTimeout(() => resolve('prazo'), AGENDA_DEADLINE_MS)
      timer.unref()
    })
    try {
      const outcome = await Promise.race([socket.resyncAppState([CONTACTS_COLLECTION], false).then(() => 'ok' as const), deadline])
      if (!current()) return
      if (outcome === 'prazo') {
        log(`a cópia dos contatos não chegou em ${AGENDA_DEADLINE_MS / 60_000} min`)
        return
      }
      // O Baileys entrega os contatos da cópia em lote, ~100 ms depois de o pedido terminar: a conta
      // feita na hora dava zero.
      await new Promise((resolve) => setTimeout(resolve, 1_000).unref())
      if (!current()) return
      const saved = this.agenda.savedCount
      // Sem nenhum: a conta não tem contato salvo, ou o Baileys deixou a coleção esperando a chave
      // (ele a pede de novo quando a chave chega). Na próxima subida do bridge, pede outra vez.
      log(saved > 0 ? `agenda recuperada (${saved} contatos salvos)` : 'a cópia dos contatos veio sem nome salvo')
    } catch (error) {
      log(`não consegui recuperar a agenda (${error instanceof Error ? error.name : typeof error})`)
    } finally {
      clearTimeout(timer)
    }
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

/** A coleção do estado da conta em que o WhatsApp guarda os contatos salvos no telefone. */
const CONTACTS_COLLECTION = 'critical_unblock_low'

/**
 * Sessão que já passou da primeira sincronização (o WhatsApp não manda os contatos de novo) e cuja
 * agenda está sem nenhum nome salvo: a de antes de a agenda ser gravada, ou uma que se perdeu.
 */
export function needsAgenda(session: Pick<Session, 'isRegistered' | 'syncedBefore'>, agenda: Pick<Agenda, 'savedCount'>): boolean {
  return session.isRegistered() && session.syncedBefore() && agenda.savedCount === 0
}

/**
 * Quem vira aviso ao Helper (e pode virar decisão): o que chegou agora e o pendente das últimas
 * 24 horas. O histórico e o pendente mais antigo ficam só na memória, para a prévia e o contexto.
 */
export function notifies(origin: Origin, sentAt: string, now: number): boolean {
  if (origin === 'live') return true
  if (origin === 'history') return false
  const sent = Date.parse(sentAt)
  return Number.isFinite(sent) && sent >= now - PENDING_WINDOW_MS
}

function isPerson(jid: string): boolean {
  return isPnUser(jid) === true || isLidUser(jid) === true
}

/** O que é preciso para baixar o áudio depois, se a mensagem for um. */
function audioRef(raw: WAMessage): MediaRef | null {
  const audio = normalizeMessageContent(raw.message)?.audioMessage
  if (!audio?.mediaKey || (!audio.url && !audio.directPath)) return null
  return {
    media: { url: audio.url, directPath: audio.directPath, mediaKey: audio.mediaKey },
    mimeType: audio.mimetype ?? null,
    seconds: audio.seconds ?? null,
    size: audio.fileLength == null ? null : toNumber(audio.fileLength),
  }
}

/** O que é preciso para baixar a imagem depois, se a mensagem for uma foto. */
function imageRef(raw: WAMessage): MediaRef | null {
  const image = normalizeMessageContent(raw.message)?.imageMessage
  if (!image?.mediaKey || (!image.url && !image.directPath)) return null
  return {
    media: { url: image.url, directPath: image.directPath, mediaKey: image.mediaKey },
    mimeType: image.mimetype ?? null,
    seconds: null,
    size: image.fileLength == null ? null : toNumber(image.fileLength),
  }
}

function statusCode(error: unknown): number | undefined {
  const output = (error as { output?: { statusCode?: unknown } } | undefined)?.output
  return typeof output?.statusCode === 'number' ? output.statusCode : undefined
}
