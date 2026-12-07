// Contrato do bridge: docs/CONTRACTS.md, seção 8. Mudou aqui? Mude lá no mesmo commit.

/** Lista completa dos métodos. Um teste falha se o bridge expuser qualquer outro. */
export const METHODS = ['status', 'connect', 'disconnect', 'listChats', 'history', 'audio', 'image'] as const
export type MethodName = (typeof METHODS)[number]

/** Lista completa das notificações (bridge → Helper). */
export const NOTIFICATIONS = ['qr', 'status', 'message'] as const
export type NotificationName = (typeof NOTIFICATIONS)[number]

export type ConnectionState = 'disconnected' | 'waitingForQR' | 'connecting' | 'connected'

export type Status = {
  state: ConnectionState
  me: string | null
  lastSyncAt: string | null
}

export type ChatSummary = {
  id: string
  name: string
  isGroup: boolean
  participantCount: number | null
  lastMessageAt: string | null
}

export type Attachment = {
  type: string
  mimeType: string | null
  fileName: string | null
  size: number | null
}

export type Message = {
  id: string
  chat: string
  chatName: string
  isGroup: boolean
  sender: string
  senderName: string
  text: string
  mentionsMe: boolean
  quoted: { id: string; senderName: string; text: string } | null
  attachments: Attachment[]
  /** Sempre `null`: o bridge não baixa áudio sozinho. O Helper pede pelo método `audio`. */
  audioPath: string | null
  sentAt: string
}

export type NotificationParams = {
  qr: { code: string }
  status: Status
  message: Message
}

export type Notify = <Name extends NotificationName>(name: Name, params: NotificationParams[Name]) => void

/** O que o bridge sabe fazer. Só leitura: não há como enviar, editar, apagar, marcar ou reagir. */
export interface Backend {
  status(): Status
  connect(sessionDir: string): Promise<void>
  disconnect(wipeSession: boolean): Promise<void>
  listChats(query: string | null, limit: number): ChatSummary[]
  history(chat: string, since: Date, limit: number): Message[]
  /** Baixa o áudio de uma mensagem recente para um arquivo em `dir` e devolve o caminho. */
  audio(chat: string, id: string, dir: string): Promise<string>
  /** Baixa a imagem de uma mensagem recente para um arquivo em `dir` e devolve o caminho. */
  image(chat: string, id: string, dir: string): Promise<string>
}
