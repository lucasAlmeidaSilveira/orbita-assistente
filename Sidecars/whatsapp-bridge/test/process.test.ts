// O processo de verdade: só JSON-RPC no stdout, nada de conteúdo no stderr, sai ao fechar o stdin.
import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { randomBytes } from 'node:crypto'
import { join } from 'node:path'
import { createInterface } from 'node:readline'
import { test } from 'node:test'

test('o processo atende pelo stdin e encerra quando o Helper fecha a entrada', async () => {
  const child = spawn(process.execPath, [join(import.meta.dirname, '..', 'src', 'main.ts')], {
    env: { ...process.env, ORBITA_SESSION_KEY: randomBytes(32).toString('base64') },
    stdio: ['pipe', 'pipe', 'pipe'],
  })
  const lines: unknown[] = []
  const reader = createInterface({ input: child.stdout })
  const answered = new Promise<void>((resolve) => {
    reader.on('line', (line) => {
      lines.push(JSON.parse(line))
      if (lines.length === 2) resolve()
    })
  })
  child.stdin.write('{"jsonrpc":"2.0","id":1,"method":"status"}\n')
  child.stdin.write('{"jsonrpc":"2.0","id":2,"method":"sendMessage","params":{"to":"x","text":"y"}}\n')
  await answered
  child.stdin.end()
  const code = await new Promise<number | null>((resolve) => child.once('exit', resolve))

  assert.equal(code, 0)
  const byId = new Map(lines.map((line) => [(line as { id: number }).id, line]))
  assert.deepEqual(byId.get(1), { jsonrpc: '2.0', id: 1, result: { state: 'disconnected', me: null, lastSyncAt: null } })
  assert.equal((byId.get(2) as { error: { code: number } }).error.code, -32601)
})
