import assert from 'node:assert/strict'
import { test } from 'node:test'
import { cell, InvalidRequest, parseRequest, READ_ONLY, runQueries, runStatement } from '../src/query.ts'
import type { Request, Session } from '../src/query.ts'

function request(statements: string[], more: Partial<Request> = {}): Request {
  return {
    host: 'banco.exemplo', port: 3306, database: 'loja', user: 'leitor', password: 'segredo', statements,
    maxRows: 3, maxCellChars: 20, maxChars: 1_000, statementTimeoutMs: 5_000, connectTimeoutMs: 1_000, ...more,
  }
}

/** Uma sessão de mentira: guarda o que foi mandado e devolve as linhas prontas. */
class FakeSession implements Session {
  sent: string[] = []
  closed = 0
  rows: unknown[][]
  failOn: string | undefined
  constructor(rows: unknown[][] = [], failOn?: string) {
    this.rows = rows
    this.failOn = failOn
  }

  async command(sql: string): Promise<void> {
    this.sent.push(sql)
    if (this.failOn !== undefined && sql.startsWith(this.failOn)) throw new Error(`recusado: ${sql}`)
  }

  async stream(sql: string, onColumns: (names: string[]) => void, onRow: (row: unknown[]) => boolean): Promise<void> {
    this.sent.push(sql)
    onColumns(['id', 'nome'])
    for (const row of this.rows) if (!onRow(row)) return
  }

  close(): void { this.closed += 1 }
}

test('a sessão é aberta só para leitura antes da consulta, nesta ordem', async () => {
  const session = new FakeSession([[1, 'Ana']])
  const result = await runStatement(session, 'SELECT id, nome FROM clientes', request([]))
  assert.deepEqual(session.sent, [
    'SET SESSION TRANSACTION READ ONLY',
    'SET SESSION max_execution_time = 5000',
    'START TRANSACTION READ ONLY',
    'SELECT id, nome FROM clientes',
  ])
  assert.deepEqual(result, { columns: ['id', 'nome'], rows: [['1', 'Ana']], truncated: false })
})

for (const command of READ_ONLY) {
  test(`se "${command}" falha, a consulta não roda`, async () => {
    const session = new FakeSession([[1, 'Ana']], command)
    const results = await runQueries(request(['SELECT 1']), async () => session)
    assert.equal(results.length, 1)
    assert.ok('error' in results[0]! && results[0].error.includes('recusado'))
    assert.ok(!session.sent.includes('SELECT 1'), 'a consulta saiu sem a sessão só de leitura')
    assert.ok(session.closed > 0)
  })
}

test('o prazo do banco é opcional: sem a variável, a consulta roda do mesmo jeito', async () => {
  const session = new FakeSession([[1, 'Ana']], 'SET SESSION max_execution_time')
  const results = await runQueries(request(['SELECT 1']), async () => session)
  assert.deepEqual(results, [{ columns: ['id', 'nome'], rows: [['1', 'Ana']], truncated: false }])
})

test('o resultado é cortado nas linhas e no tamanho, e avisa', async () => {
  const many = new FakeSession([[1, 'a'], [2, 'b'], [3, 'c'], [4, 'd']])
  const byRows = await runStatement(many, 'SELECT 1', request([]))
  assert.equal(byRows.rows.length, 3)
  assert.equal(byRows.truncated, true)

  const wide = new FakeSession([[1, 'x'.repeat(200)], [2, 'y'.repeat(200)]])
  const bySize = await runStatement(wide, 'SELECT 1', request([], { maxCellChars: 200, maxChars: 256 }))
  assert.equal(bySize.rows.length, 1)
  assert.equal(bySize.truncated, true)
})

test('cada consulta tem a conexão dela, fechada no fim; uma que falha não derruba as outras', async () => {
  const sessions: FakeSession[] = []
  const results = await runQueries(request(['SELECT 1', 'SELECT 2']), async () => {
    const session = new FakeSession([[sessions.length + 1, 'ok']])
    if (sessions.length === 0) {
      session.stream = async () => { throw Object.assign(new Error("Table 'loja.nada' doesn't exist"), { code: 'ER_NO_SUCH_TABLE' }) }
    }
    sessions.push(session)
    return session
  })
  assert.equal(sessions.length, 2)
  assert.deepEqual(results[0], { error: "ER_NO_SUCH_TABLE: Table 'loja.nada' doesn't exist" })
  assert.deepEqual(results[1], { columns: ['id', 'nome'], rows: [['2', 'ok']], truncated: false })
  assert.ok(sessions.every((session) => session.closed > 0))
})

test('sem conexão, as consultas seguintes não tentam de novo', async () => {
  let attempts = 0
  const results = await runQueries(request(['SELECT 1', 'SELECT 2', 'SELECT 3']), async () => {
    attempts += 1
    throw Object.assign(new Error('connect ECONNREFUSED 127.0.0.1:1'), { code: 'ECONNREFUSED' })
  })
  assert.equal(attempts, 1)
  assert.equal(results.length, 3)
  for (const result of results) assert.ok('error' in result && result.error.startsWith('não conectou: '))
})

test('a senha não aparece no erro', async () => {
  const results = await runQueries(request(['SELECT 1']), async () => {
    throw Object.assign(new Error("Access denied for user 'leitor'@'10.0.0.1' (using password: YES)"), { code: 'ER_ACCESS_DENIED_ERROR' })
  })
  assert.ok(!JSON.stringify(results).includes('segredo'))
})

test('as células viram texto', () => {
  assert.equal(cell(null, 10), null)
  assert.equal(cell(undefined, 10), null)
  assert.equal(cell(12, 10), '12')
  assert.equal(cell('abcdefghijkl', 10), 'abcdefghij…')
  assert.equal(cell({ a: 1 }, 20), '{"a":1}')
  assert.equal(cell(Buffer.from([1, 2, 3]), 20), '<binário, 3 bytes>')
})

test('o pedido fora do formato é recusado', () => {
  const good = JSON.stringify(request(['SELECT 1']))
  assert.equal(parseRequest(good).statements.length, 1)
  assert.throws(() => parseRequest('não é json'), InvalidRequest)
  assert.throws(() => parseRequest(JSON.stringify(request([]))), InvalidRequest)
  assert.throws(() => parseRequest(JSON.stringify({ ...request(['SELECT 1']), port: 'x' })), InvalidRequest)
  assert.throws(() => parseRequest(JSON.stringify({ ...request(['SELECT 1']), host: '' })), InvalidRequest)
  // A senha vazia existe (banco local).
  assert.equal(parseRequest(JSON.stringify(request(['SELECT 1'], { password: '' }))).password, '')
})
