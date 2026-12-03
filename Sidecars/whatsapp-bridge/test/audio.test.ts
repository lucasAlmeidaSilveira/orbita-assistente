// O áudio só vai a disco quando o Helper pede, com permissões fechadas, e nunca passa do teto.
import assert from 'node:assert/strict'
import { mkdtempSync, readFileSync, readdirSync, rmSync, statSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { Readable } from 'node:stream'
import { test } from 'node:test'
import { AudioShelf, MAX_AUDIO_BYTES, saveAudio, type AudioRef } from '../src/audio.ts'
import { ErrorCode, RpcError } from '../src/rpc.ts'
import { FakeBackend, makeServer } from './support.ts'

const ANA = '5511900000001@s.whatsapp.net'

function ref(extra: Partial<AudioRef> = {}): AudioRef {
  return { media: { url: 'https://mmg.whatsapp.net/x', mediaKey: new Uint8Array(32) }, mimeType: 'audio/ogg; codecs=opus', seconds: 12, size: 4, ...extra }
}

function folder(): string {
  return mkdtempSync(join(tmpdir(), 'orbita-audio-'))
}

test('audio exige conversa, id e pasta, e devolve o caminho', async () => {
  const backend = new FakeBackend()
  const { call } = makeServer(backend)
  assert.equal((await call('audio', { chat: ANA, id: 'A1' })).error?.code, ErrorCode.invalidParams)
  assert.equal((await call('audio', { chat: ANA, dir: '/tmp/x' })).error?.code, ErrorCode.invalidParams)
  assert.deepEqual((await call('audio', { chat: ANA, id: 'A1', dir: '/tmp/x' })).result, { path: '/tmp/x/audio.ogg' })
  assert.deepEqual(backend.calls, [`audio:${ANA}:A1:/tmp/x`])
})

test('o áudio baixado fica num arquivo 0600 dentro de uma pasta 0700', async () => {
  const root = folder()
  const dir = join(root, 'audio')
  try {
    const path = await saveAudio(ref(), dir, async () => Readable.from([Buffer.from('OggS'), Buffer.from('fim')]))
    assert.equal(readFileSync(path, 'utf8'), 'OggSfim')
    assert.equal(statSync(path).mode & 0o777, 0o600)
    assert.equal(statSync(dir).mode & 0o777, 0o700)
    assert.ok(path.startsWith(dir + '/') && path.endsWith('.ogg'))
    assert.equal(path.includes('A1'), false, 'o nome do arquivo não vem da mensagem')
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('áudio longo ou grande demais é recusado sem baixar nada', async () => {
  const root = folder()
  try {
    let downloads = 0
    const download = async () => {
      downloads += 1
      return Readable.from([Buffer.from('x')])
    }
    await assert.rejects(saveAudio(ref({ seconds: 601 }), root, download), RpcError)
    await assert.rejects(saveAudio(ref({ size: MAX_AUDIO_BYTES + 1 }), root, download), RpcError)
    await assert.rejects(saveAudio(ref(), 'relativa/audio', download), RpcError)
    assert.equal(downloads, 0)
    assert.deepEqual(readdirSync(root), [])
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('download que falha ou passa do teto não deixa arquivo, nem leva o motivo original', async () => {
  const root = folder()
  try {
    const broken = async () => {
      throw new Error('GET https://mmg.whatsapp.net/segredo falhou')
    }
    await assert.rejects(saveAudio(ref(), root, broken), (error: unknown) => {
      assert.ok(error instanceof RpcError)
      assert.equal(error.message.includes('segredo'), false)
      return true
    })

    // A mensagem declarou 4 bytes, mas o download não para: o teto corta.
    const endless = async () => Readable.from((function* () {
      const chunk = Buffer.alloc(1024 * 1024)
      for (let index = 0; index < 32; index += 1) yield chunk
    })())
    await assert.rejects(saveAudio(ref(), root, endless), RpcError)
    assert.deepEqual(readdirSync(root), [])
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('download que não termina no prazo é interrompido e não deixa arquivo', async () => {
  const root = folder()
  try {
    // Abre e nunca manda o fim: o Helper já teria desistido do pedido.
    const stalled = async () => new Readable({ read() { this.push(Buffer.from('OggS')); this.pause() } })
    await assert.rejects(saveAudio(ref(), root, stalled, 40), RpcError)
    assert.deepEqual(readdirSync(root), [])
    // Nem chega a abrir.
    const never = () => new Promise<Readable>(() => {})
    await assert.rejects(saveAudio(ref(), root, never, 40), (error: unknown) => {
      assert.ok(error instanceof RpcError)
      assert.equal(error.message, 'Não consegui baixar o áudio.')
      return true
    })
    assert.deepEqual(readdirSync(root), [])
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('a prateleira guarda só os áudios mais recentes e esvazia junto com a sessão', () => {
  const shelf = new AudioShelf(2)
  shelf.put(ANA, 'A1', ref({ seconds: 1 }))
  shelf.put(ANA, 'A2', ref({ seconds: 2 }))
  shelf.put(ANA, 'A3', ref({ seconds: 3 }))
  assert.equal(shelf.get(ANA, 'A1'), null, 'o mais antigo saiu')
  assert.equal(shelf.get(ANA, 'A3')?.seconds, 3)
  assert.equal(shelf.get('outra@s.whatsapp.net', 'A3'), null, 'a conversa faz parte da chave')
  assert.equal(shelf.size, 2)
  shelf.clear()
  assert.equal(shelf.size, 0)
})
