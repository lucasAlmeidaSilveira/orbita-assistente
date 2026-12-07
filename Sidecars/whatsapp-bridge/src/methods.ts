// A superfície RPC inteira do bridge. É aqui, e só aqui, que um método passa a existir.
import { NOTIFICATIONS, type Backend, type MethodName, type Notify } from './protocol.ts'
import { ErrorCode, RpcError, isRecord, type Handler } from './rpc.ts'

const MAX_CHATS = 500
const MAX_HISTORY = 1000

export function createMethods(backend: Backend): Record<MethodName, Handler> {
  return {
    status: () => backend.status(),

    connect: async (params) => {
      const sessionDir = text(params, 'sessionDir')
      await backend.connect(sessionDir)
      return { ok: true }
    },

    disconnect: async (params) => {
      const wipeSession = isRecord(params) && params.wipeSession === true
      await backend.disconnect(wipeSession)
      return { ok: true }
    },

    listChats: (params) => {
      const query = isRecord(params) && typeof params.query === 'string' ? params.query : null
      return backend.listChats(query, limit(params, 50, MAX_CHATS))
    },

    history: (params) => {
      const chat = text(params, 'chat')
      const since = new Date(text(params, 'since'))
      if (Number.isNaN(since.getTime())) throw new RpcError(ErrorCode.invalidParams, '“since” não é uma data ISO 8601')
      return backend.history(chat, since, limit(params, 200, MAX_HISTORY))
    },

    audio: async (params) => {
      const path = await backend.audio(text(params, 'chat'), text(params, 'id'), text(params, 'dir'))
      return { path }
    },

    image: async (params) => {
      const path = await backend.image(text(params, 'chat'), text(params, 'id'), text(params, 'dir'))
      return { path }
    },
  }
}

function text(params: unknown, key: string): string {
  const value = isRecord(params) ? params[key] : undefined
  if (typeof value !== 'string' || value === '') {
    throw new RpcError(ErrorCode.invalidParams, `Falta o parâmetro “${key}”`)
  }
  return value
}

function limit(params: unknown, fallback: number, max: number): number {
  const value = isRecord(params) ? params.limit : undefined
  if (typeof value !== 'number' || !Number.isInteger(value) || value < 1) return fallback
  return Math.min(value, max)
}

/** Só as notificações do contrato saem do bridge. */
export function createNotifier(send: (method: string, params: unknown) => void): Notify {
  return (name, params) => {
    if (!NOTIFICATIONS.includes(name)) throw new Error(`Notificação fora do contrato: ${String(name)}`)
    send(name, params)
  }
}
