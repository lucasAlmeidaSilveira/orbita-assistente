// JSON-RPC 2.0, uma mensagem por linha. O Helper é o cliente; notificações não têm `id`.
import { createInterface } from 'node:readline'
import type { Readable } from 'node:stream'

export const ErrorCode = {
  parse: -32700,
  invalidRequest: -32600,
  methodNotFound: -32601,
  invalidParams: -32602,
  application: -32000,
} as const

/** Erro com código JSON-RPC, levado ao Helper como está. */
export class RpcError extends Error {
  readonly code: number

  constructor(code: number, message: string) {
    super(message)
    this.code = code
  }
}

export type Handler = (params: unknown) => unknown | Promise<unknown>
type Id = string | number | null

export class RpcServer {
  private readonly handlers: ReadonlyMap<string, Handler>
  private readonly write: (line: string) => void

  constructor(handlers: Readonly<Record<string, Handler>>, write: (line: string) => void) {
    this.handlers = new Map(Object.entries(handlers))
    this.write = write
  }

  /** Atende cada linha de `input`. A promessa termina quando a entrada fecha (o Helper saiu). */
  listen(input: Readable): Promise<void> {
    const lines = createInterface({ input, crlfDelay: Infinity })
    lines.on('line', (line) => {
      if (line.trim() !== '') void this.handle(line)
    })
    return new Promise((resolve) => lines.once('close', resolve))
  }

  notify(method: string, params: unknown): void {
    this.send({ jsonrpc: '2.0', method, params })
  }

  async handle(line: string): Promise<void> {
    let request: unknown
    try {
      request = JSON.parse(line)
    } catch {
      this.fail(null, ErrorCode.parse, 'JSON inválido')
      return
    }
    if (!isRecord(request) || request.jsonrpc !== '2.0' || typeof request.method !== 'string') {
      this.fail(idOf(request), ErrorCode.invalidRequest, 'Pedido fora do JSON-RPC 2.0')
      return
    }
    const id = idOf(request)
    const handler = this.handlers.get(request.method)
    if (!handler) {
      this.fail(id, ErrorCode.methodNotFound, `Método desconhecido: ${request.method}`)
      return
    }
    try {
      const result = await handler(request.params)
      // Pedido sem `id` é notificação: não tem resposta.
      if ('id' in request) this.send({ jsonrpc: '2.0', id, result: result ?? null })
    } catch (error) {
      if (!('id' in request)) return
      if (error instanceof RpcError) {
        this.fail(id, error.code, error.message)
      } else {
        // Só o tipo do erro: a mensagem de um erro inesperado pode carregar conteúdo de conversa.
        this.fail(id, ErrorCode.application, `Falha no bridge (${error instanceof Error ? error.name : 'erro'})`)
      }
    }
  }

  private fail(id: Id, code: number, message: string): void {
    this.send({ jsonrpc: '2.0', id, error: { code, message } })
  }

  private send(message: unknown): void {
    this.write(JSON.stringify(message))
  }
}

function idOf(request: unknown): Id {
  if (!isRecord(request)) return null
  const id = request.id
  return typeof id === 'string' || typeof id === 'number' ? id : null
}

export function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}
