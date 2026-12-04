// O processo de verdade: só JSON-RPC no stdout, nada de conteúdo no stderr, sai ao fechar o stdin
// e também quando o Helper some sem fechar (o stdio quebra).
import assert from 'node:assert/strict'
import { type ChildProcessWithoutNullStreams, spawn } from 'node:child_process'
import { randomBytes } from 'node:crypto'
import { join } from 'node:path'
import { type Interface, createInterface } from 'node:readline'
import { test } from 'node:test'

/** O bridge como o Helper o inicia. */
function spawnBridge(): ChildProcessWithoutNullStreams {
  return spawn(process.execPath, [join(import.meta.dirname, '..', 'src', 'main.ts')], {
    env: { ...process.env, ORBITA_SESSION_KEY: randomBytes(32).toString('base64') },
    stdio: ['pipe', 'pipe', 'pipe'],
  })
}

/** O resultado de `promise`, ou `fallback` se passar de `ms`. */
async function within<T, F>(promise: Promise<T>, ms: number, fallback: F): Promise<T | F> {
  let timer: NodeJS.Timeout | undefined
  const late = new Promise<F>((resolve) => {
    timer = setTimeout(() => resolve(fallback), ms)
  })
  try {
    return await Promise.race([promise, late])
  } finally {
    clearTimeout(timer)
  }
}

/** O código de saída, ou `'no ar'` se o processo não saiu no prazo. */
function exitCode(child: ChildProcessWithoutNullStreams, ms: number): Promise<number | null | 'no ar'> {
  if (child.exitCode !== null) return Promise.resolve(child.exitCode)
  return within(new Promise<number | null>((resolve) => child.once('exit', resolve)), ms, 'no ar' as const)
}

/** A resposta com este `id`, lida do stdout. */
function reply(lines: Interface, id: number): Promise<unknown> {
  return new Promise((resolve) => {
    lines.on('line', (line) => {
      const message = JSON.parse(line) as { id?: number }
      if (message.id === id) resolve(message)
    })
  })
}

const status = (id: number) => `{"jsonrpc":"2.0","id":${id},"method":"status"}\n`
const disconnected = (id: number) => ({ jsonrpc: '2.0', id, result: { state: 'disconnected', me: null, lastSyncAt: null } })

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

// O órfão de 02/12/2026: o Helper morria, o stderr fechava e cada linha de log dava EPIPE, que
// virava exceção não tratada, cujo aviso escrevia no stderr de novo. O laço ocupava um núcleo
// inteiro, não deixava o stdin ser lido e o processo nunca saía. Cada teste mata o filho no fim.

test('com o stderr fechado o bridge segue atendendo, sem laço de erro, e sai quando o stdin fecha', { timeout: 20_000 }, async () => {
  const child = spawnBridge()
  // O Helper parou de ler o stderr: a primeira linha de log já falha.
  child.stderr.destroy()
  try {
    const lines = createInterface({ input: child.stdout })
    const answered = reply(lines, 1)
    child.stdin.write(status(1))
    assert.deepEqual(await within(answered, 3_000, 'sem resposta'), disconnected(1))
    child.stdin.end()
    assert.equal(await exitCode(child, 6_000), 0)
  } finally {
    child.kill('SIGKILL')
  }
})

test('quando o Helper morre (stdin, stdout e stderr fecham de uma vez), o bridge sai sozinho', { timeout: 20_000 }, async () => {
  const child = spawnBridge()
  try {
    const lines = createInterface({ input: child.stdout })
    const answered = reply(lines, 1)
    child.stdin.write(status(1))
    assert.deepEqual(await within(answered, 3_000, 'sem resposta'), disconnected(1))
    lines.close()
    child.stdout.destroy()
    child.stderr.destroy()
    child.stdin.destroy()
    assert.equal(await exitCode(child, 6_000), 0)
  } finally {
    child.kill('SIGKILL')
  }
})

test('com o stdout fechado não há com quem falar: o bridge sai, mesmo com o stdin aberto', { timeout: 20_000 }, async () => {
  const child = spawnBridge()
  child.stdout.destroy()
  try {
    // A resposta não tem para onde ir.
    child.stdin.write(status(1))
    assert.equal(await exitCode(child, 6_000), 0)
  } finally {
    child.kill('SIGKILL')
  }
})
