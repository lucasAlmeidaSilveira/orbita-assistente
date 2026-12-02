import assert from 'node:assert/strict'
import { randomBytes } from 'node:crypto'
import { mkdtemp, readFile, readdir, rm, stat } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test, type TestContext } from 'node:test'
import { openSession } from '../src/session.ts'
import { Vault, takeSessionKey } from '../src/vault.ts'

async function temporaryFolder(t: TestContext): Promise<string> {
  const folder = await mkdtemp(join(tmpdir(), 'orbita-sessao-'))
  t.after(() => rm(folder, { recursive: true, force: true }))
  return join(folder, 'sessao')
}

test('grava cifrado e relê com a mesma chave', async (t) => {
  const folder = await temporaryFolder(t)
  const key = randomBytes(32)
  const vault = new Vault(folder, key)
  await vault.open()
  await vault.write('session-5511900000001.0', 'segredo do dispositivo')

  assert.equal(await new Vault(folder, key).read('session-5511900000001.0'), 'segredo do dispositivo')

  const files = await readdir(folder)
  assert.equal(files.length, 1)
  // Nem o conteúdo nem o nome (que tem o telefone) aparecem em disco.
  assert.equal(files[0]!.includes('5511900000001'), false)
  const raw = await readFile(join(folder, files[0]!))
  assert.equal(raw.includes('segredo'), false)
  assert.equal((await stat(join(folder, files[0]!))).mode & 0o777, 0o600)
  assert.equal((await stat(folder)).mode & 0o777, 0o700)
})

test('chave errada não abre nada', async (t) => {
  const folder = await temporaryFolder(t)
  const vault = new Vault(folder, randomBytes(32))
  await vault.open()
  await vault.write('creds', '{"a":1}')
  assert.equal(await new Vault(folder, randomBytes(32)).read('creds'), null)
})

test('arquivo adulterado ou trocado de lugar não abre', async (t) => {
  const folder = await temporaryFolder(t)
  const key = randomBytes(32)
  const vault = new Vault(folder, key)
  await vault.open()
  await vault.write('a', 'conteúdo de a')
  await vault.write('b', 'conteúdo de b')
  const [first, second] = (await readdir(folder)).sort()
  const { copyFile } = await import('node:fs/promises')
  await copyFile(join(folder, first!), join(folder, second!))
  const values = [await vault.read('a'), await vault.read('b')]
  // Um dos dois agora tem o arquivo do outro: esse não abre; o intacto continua abrindo.
  assert.equal(values.filter((value) => value === null).length, 1)
})

test('escritas seguidas na mesma entrada ficam com a última; remover e apagar tudo funcionam', async (t) => {
  const folder = await temporaryFolder(t)
  const vault = new Vault(folder, randomBytes(32))
  await vault.open()
  await Promise.all([vault.write('creds', '1'), vault.write('creds', '2'), vault.write('creds', '3')])
  assert.equal(await vault.read('creds'), '3')
  assert.equal((await readdir(folder)).length, 1)

  await vault.remove('creds')
  assert.equal(await vault.read('creds'), null)

  await vault.write('creds', '4')
  await vault.wipe()
  await assert.rejects(stat(folder))
})

test('a chave sai do ambiente depois de lida e precisa ter 32 bytes', () => {
  const env: NodeJS.ProcessEnv = { ORBITA_SESSION_KEY: randomBytes(32).toString('base64') }
  assert.equal(takeSessionKey(env)?.length, 32)
  assert.equal(env.ORBITA_SESSION_KEY, undefined)
  assert.equal(takeSessionKey({ ORBITA_SESSION_KEY: 'curta' }), null)
  assert.equal(takeSessionKey({}), null)
  assert.throws(() => new Vault('/tmp/x', randomBytes(16)))
})

test('a sessão do Baileys sobrevive a fechar e abrir, sem texto puro em disco', async (t) => {
  const folder = await temporaryFolder(t)
  const key = randomBytes(32)
  const first = await openSession(new Vault(folder, key))
  assert.equal(first.isRegistered(), false)
  first.state.creds.me = { id: '5511900000001:3@s.whatsapp.net', name: 'Número de teste' }
  await first.saveCreds()
  await first.state.keys.set({ 'pre-key': { '7': { public: new Uint8Array([1, 2, 3]), private: new Uint8Array([4, 5, 6]) } } })

  const second = await openSession(new Vault(folder, key))
  assert.equal(second.isRegistered(), true)
  assert.equal(second.state.creds.me?.id, '5511900000001:3@s.whatsapp.net')
  assert.deepEqual(Buffer.from(second.state.creds.noiseKey.private), Buffer.from(first.state.creds.noiseKey.private))
  const stored = await second.state.keys.get('pre-key', ['7', '8'])
  assert.deepEqual([...stored['7']!.public], [1, 2, 3])
  assert.equal(stored['8'], undefined)

  for (const file of await readdir(folder)) {
    const raw = await readFile(join(folder, file))
    assert.equal(raw.includes('5511900000001'), false)
    assert.equal(raw.includes('noiseKey'), false)
  }

  await second.state.keys.set({ 'pre-key': { '7': null } })
  const third = await openSession(new Vault(folder, key))
  assert.deepEqual(await third.state.keys.get('pre-key', ['7']), {})
})

test('o telefone de um LID sai do mapa que a sessão guarda, sem rede', async (t) => {
  const folder = await temporaryFolder(t)
  const session = await openSession(new Vault(folder, randomBytes(32)))
  assert.equal(await session.phoneOfLid('222222222222222'), null)
  // É assim que o Baileys grava o par: `<telefone>` → LID e `<lid>_reverse` → telefone.
  await session.state.keys.set({ 'lid-mapping': { '5511900000001': '222222222222222', '222222222222222_reverse': '5511900000001' } })
  assert.equal(await session.phoneOfLid('222222222222222'), '5511900000001')
  assert.equal(await session.phoneOfLid('333333333333333'), null)
})
