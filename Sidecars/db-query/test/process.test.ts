// O processo de verdade: o que ele devolve ao Helper quando o pedido não presta ou o banco não responde.
import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { join } from 'node:path'
import { test } from 'node:test'

const main = join(import.meta.dirname, '..', 'src', 'main.ts')

function run(input: string): Promise<{ status: number | null; output: string; error: string }> {
  return new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [main], { stdio: ['pipe', 'pipe', 'pipe'] })
    let output = ''
    let error = ''
    child.stdout.on('data', (chunk) => { output += String(chunk) })
    child.stderr.on('data', (chunk) => { error += String(chunk) })
    child.on('error', reject)
    child.on('close', (status) => resolve({ status, output, error }))
    child.stdin.end(input)
  })
}

function request(port: number, statements: string[], more: Record<string, unknown> = {}): string {
  return JSON.stringify({
    host: '127.0.0.1', port, database: 'loja', user: 'leitor', password: 'segredo-de-teste', statements,
    maxRows: 2, maxCellChars: 50, maxChars: 2_000, statementTimeoutMs: 5_000, connectTimeoutMs: 2_000, ...more,
  })
}

test('pedido que não é JSON sai com erro, sem resultado', async () => {
  const result = await run('isto não é um pedido')
  assert.equal(result.status, 2)
  assert.equal(result.output, '')
  assert.match(result.error, /pedido inválido/)
})

test('sem banco na porta, cada consulta volta com o motivo e a senha não aparece', async () => {
  const result = await run(request(1, ['SELECT 1', 'SELECT 2']))
  assert.equal(result.status, 0)
  const { results } = JSON.parse(result.output) as { results: { error?: string }[] }
  assert.equal(results.length, 2)
  for (const item of results) assert.match(item.error ?? '', /^não conectou: /)
  assert.ok(!(result.output + result.error).includes('segredo-de-teste'))
})
