// As consultas de um pedido. Este conector é somente leitura por construção: a sessão é aberta
// só para leitura antes de qualquer consulta, e se isso falhar a consulta não roda. Não existe
// caminho que grave no banco. Não acrescente um.

export interface Request {
  host: string
  port: number
  database: string
  user: string
  password: string
  statements: string[]
  /** Linhas por consulta; a que passar é cortada. */
  maxRows: number
  /** Caracteres por célula. */
  maxCellChars: number
  /** Caracteres por resultado, somando as células. */
  maxChars: number
  statementTimeoutMs: number
  connectTimeoutMs: number
}

export interface Rows {
  columns: string[]
  rows: (string | null)[][]
  truncated: boolean
}

export type Result = Rows | { error: string }

/** A conexão mínima de que uma consulta precisa. Os testes trocam por uma de mentira. */
export interface Session {
  /** Um comando de sessão, sem resultado. */
  command(sql: string): Promise<void>
  /** Roda a consulta e entrega as linhas uma a uma; `onRow` devolve `false` para parar. */
  stream(sql: string, onColumns: (names: string[]) => void, onRow: (row: unknown[]) => boolean): Promise<void>
  /** Fecha na hora, sem esperar o servidor. O que estava aberto é desfeito. */
  close(): void
}

export type Connect = (request: Request) => Promise<Session>

/** O que abre a sessão só para leitura. Os dois precisam dar certo, ou a consulta não roda. */
export const READ_ONLY = ['SET SESSION TRANSACTION READ ONLY', 'START TRANSACTION READ ONLY'] as const

export class InvalidRequest extends Error {}

export function parseRequest(text: string): Request {
  let raw: unknown
  try {
    raw = JSON.parse(text)
  } catch {
    throw new InvalidRequest('o pedido não é JSON')
  }
  if (typeof raw !== 'object' || raw === null) throw new InvalidRequest('o pedido não é um objeto')
  const body = raw as Record<string, unknown>
  const text_ = (key: string, allowEmpty = false): string => {
    const value = body[key]
    if (typeof value !== 'string' || (!allowEmpty && value === '')) throw new InvalidRequest(`falta "${key}"`)
    return value
  }
  const number = (key: string, min: number, max: number): number => {
    const value = body[key]
    if (typeof value !== 'number' || !Number.isInteger(value) || value < min || value > max) {
      throw new InvalidRequest(`"${key}" fora do intervalo`)
    }
    return value
  }
  const statements = body['statements']
  if (!Array.isArray(statements) || statements.length === 0 || statements.length > 20 ||
      !statements.every((item) => typeof item === 'string' && item.trim() !== '')) {
    throw new InvalidRequest('"statements" precisa ser uma lista de consultas')
  }
  return {
    host: text_('host'),
    port: number('port', 1, 65_535),
    database: text_('database'),
    user: text_('user'),
    password: text_('password', true),
    statements: statements as string[],
    maxRows: number('maxRows', 1, 10_000),
    maxCellChars: number('maxCellChars', 16, 100_000),
    maxChars: number('maxChars', 256, 1_000_000),
    statementTimeoutMs: number('statementTimeoutMs', 1_000, 600_000),
    connectTimeoutMs: number('connectTimeoutMs', 1_000, 120_000),
  }
}

/** O valor de uma célula em texto; `null` é NULL. */
export function cell(value: unknown, maxChars: number): string | null {
  if (value === null || value === undefined) return null
  let text: string
  if (typeof value === 'string') text = value
  else if (value instanceof Uint8Array) return `<binário, ${value.byteLength} bytes>`
  else if (value instanceof Date) text = value.toISOString()
  else if (typeof value === 'object') text = JSON.stringify(value)
  else text = String(value)
  return text.length > maxChars ? `${text.slice(0, maxChars)}…` : text
}

/** O erro em uma linha, sem a pilha. O driver nunca põe a senha na mensagem. */
export function reason(error: unknown): string {
  const text = error instanceof Error ? error.message : String(error)
  const code = typeof error === 'object' && error !== null && 'code' in error ? String((error as { code: unknown }).code) : ''
  const line = text.split('\n')[0]?.trim() || 'erro sem mensagem'
  return (code && !line.includes(code) ? `${code}: ${line}` : line).slice(0, 600)
}

function withTimeout<T>(work: Promise<T>, ms: number, onTimeout: () => void): Promise<T> {
  return new Promise<T>((resolve, reject) => {
    const timer = setTimeout(() => {
      onTimeout()
      reject(new Error(`a consulta passou de ${Math.round(ms / 1_000)} s`))
    }, ms)
    work.then(
      (value) => { clearTimeout(timer); resolve(value) },
      (error: unknown) => { clearTimeout(timer); reject(error instanceof Error ? error : new Error(String(error))) },
    )
  })
}

/** Uma consulta, numa sessão aberta só para leitura. */
export async function runStatement(session: Session, sql: string, request: Request): Promise<Rows> {
  // Só leitura, ou nada: se a sessão não aceitar, a consulta não roda.
  await session.command(READ_ONLY[0])
  // O prazo do próprio banco para um SELECT. Nem todo servidor tem a variável: o relógio abaixo cobre.
  await session.command(`SET SESSION max_execution_time = ${request.statementTimeoutMs}`).catch(() => {})
  await session.command(READ_ONLY[1])

  const result: Rows = { columns: [], rows: [], truncated: false }
  let used = 0
  await session.stream(
    sql,
    (names) => { result.columns = names },
    (row) => {
      const cells = row.map((value) => cell(value, request.maxCellChars))
      const size = cells.reduce((sum, item) => sum + (item?.length ?? 4), 0)
      if (result.rows.length >= request.maxRows || used + size > request.maxChars) {
        result.truncated = true
        return false
      }
      used += size
      result.rows.push(cells)
      return true
    },
  )
  return result
}

/** Todas as consultas do pedido, na ordem: uma conexão por consulta, fechada no fim de cada uma. */
export async function runQueries(request: Request, connect: Connect): Promise<Result[]> {
  const results: Result[] = []
  let unreachable: string | undefined
  for (const sql of request.statements) {
    // Sem conexão na primeira, as outras não tentam de novo: a resposta seria a mesma, depois do mesmo prazo.
    if (unreachable !== undefined) {
      results.push({ error: unreachable })
      continue
    }
    let session: Session
    try {
      session = await connect(request)
    } catch (error) {
      unreachable = `não conectou: ${reason(error)}`
      results.push({ error: unreachable })
      continue
    }
    try {
      results.push(await withTimeout(runStatement(session, sql, request), request.statementTimeoutMs + 2_000, () => session.close()))
    } catch (error) {
      results.push({ error: reason(error) })
    } finally {
      session.close()
    }
  }
  return results
}
