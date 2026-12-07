// O áudio e a imagem só vão a disco quando o Helper pede, com permissões fechadas, e nunca passam do teto.
import assert from 'node:assert/strict'
import { mkdtempSync, readFileSync, readdirSync, rmSync, statSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { Readable } from 'node:stream'
import { test } from 'node:test'
import { MAX_AUDIO_BYTES, MAX_IMAGE_BYTES, MediaShelf, saveMedia, type MediaDownload, type MediaRef } from '../src/media.ts'
import { ErrorCode, RpcError } from '../src/rpc.ts'
import { FakeBackend, makeServer } from './support.ts'

const ANA = '5511900000001@s.whatsapp.net'

function ref(extra: Partial<MediaRef> = {}): MediaRef {
  return { media: { url: 'https://mmg.whatsapp.net/x', mediaKey: new Uint8Array(32) }, mimeType: 'audio/ogg; codecs=opus', seconds: 12, size: 4, ...extra }
}

function saveAudio(media: MediaRef, dir: string, download: MediaDownload, deadlineMs?: number): Promise<string> {
  return saveMedia('audio', media, dir, download, deadlineMs)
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
  const shelf = new MediaShelf(2)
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

test('image exige conversa, id e pasta, e devolve o caminho', async () => {
  const backend = new FakeBackend()
  const { call } = makeServer(backend)
  assert.equal((await call('image', { chat: ANA, dir: '/tmp/x' })).error?.code, ErrorCode.invalidParams)
  assert.deepEqual((await call('image', { chat: ANA, id: 'F1', dir: '/tmp/x' })).result, { path: '/tmp/x/imagem.jpg' })
  assert.deepEqual(backend.calls, [`image:${ANA}:F1:/tmp/x`])
})

test('a imagem baixada fica num arquivo 0600 com a extensão do tipo, e a grande demais é recusada', async () => {
  const root = folder()
  const dir = join(root, 'imagens')
  try {
    const photo = ref({ mimeType: 'image/jpeg', seconds: null, size: 4 })
    const path = await saveMedia('image', photo, dir, async () => Readable.from([Buffer.from([0xff, 0xd8, 0xff, 0xd9])]))
    assert.equal(statSync(path).mode & 0o777, 0o600)
    assert.equal(statSync(dir).mode & 0o777, 0o700)
    assert.ok(path.endsWith('.jpg'))
    const png = await saveMedia('image', ref({ mimeType: 'image/png', seconds: null }), dir, async () => Readable.from([Buffer.from('x')]))
    assert.ok(png.endsWith('.png'))

    let downloads = 0
    const download = async () => {
      downloads += 1
      return Readable.from([Buffer.from('x')])
    }
    await assert.rejects(saveMedia('image', ref({ size: MAX_IMAGE_BYTES + 1, seconds: null }), dir, download), (error: unknown) => {
      assert.ok(error instanceof RpcError)
      assert.equal(error.message, 'Imagem grande demais.')
      return true
    })
    // A duração não vale para imagem: só o tamanho.
    await saveMedia('image', ref({ seconds: 9999 }), dir, download)
    assert.equal(downloads, 1)
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('imagem que não baixa diz que é a imagem, sem o motivo original, e não deixa arquivo', async () => {
  const root = folder()
  try {
    const broken = async () => {
      throw new Error('GET https://mmg.whatsapp.net/segredo falhou')
    }
    await assert.rejects(saveMedia('image', ref({ mimeType: 'image/jpeg' }), root, broken), (error: unknown) => {
      assert.ok(error instanceof RpcError)
      assert.equal(error.message, 'Não consegui baixar a imagem.')
      return true
    })
    assert.deepEqual(readdirSync(root), [])
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})
