import type { Backend, ChatSummary, Message, Status } from '../src/protocol.ts'
import { createMethods } from '../src/methods.ts'
import { RpcServer } from '../src/rpc.ts'

/** Backend de mentira: guarda as chamadas e devolve o que o teste preparou. Sem WhatsApp. */
export class FakeBackend implements Backend {
  calls: string[] = []
  chats: ChatSummary[] = []
  messages: Message[] = []
  state: Status = { state: 'disconnected', me: null, lastSyncAt: null }

  status(): Status {
    this.calls.push('status')
    return this.state
  }

  async connect(sessionDir: string): Promise<void> {
    this.calls.push(`connect:${sessionDir}`)
  }

  async disconnect(wipeSession: boolean): Promise<void> {
    this.calls.push(`disconnect:${wipeSession}`)
  }

  listChats(query: string | null, limit: number): ChatSummary[] {
    this.calls.push(`listChats:${query}:${limit}`)
    return this.chats
  }

  history(chat: string, since: Date, limit: number): Message[] {
    this.calls.push(`history:${chat}:${since.toISOString()}:${limit}`)
    return this.messages
  }

  async audio(chat: string, id: string, dir: string): Promise<string> {
    this.calls.push(`audio:${chat}:${id}:${dir}`)
    return `${dir}/audio.ogg`
  }

  async image(chat: string, id: string, dir: string): Promise<string> {
    this.calls.push(`image:${chat}:${id}:${dir}`)
    return `${dir}/imagem.jpg`
  }
}

export type Reply = {
  jsonrpc: string
  id?: string | number | null
  result?: unknown
  error?: { code: number; message: string }
  method?: string
  params?: unknown
}

/** Servidor ligado ao backend de mentira, com a saída capturada em memória. */
export function makeServer(backend: Backend = new FakeBackend()) {
  const out: Reply[] = []
  const server = new RpcServer(createMethods(backend), (line) => out.push(JSON.parse(line) as Reply))
  const call = async (method: string, params?: unknown, id: number = out.length + 1): Promise<Reply> => {
    await server.handle(JSON.stringify({ jsonrpc: '2.0', id, method, params }))
    return out.at(-1)!
  }
  return { server, out, call }
}
