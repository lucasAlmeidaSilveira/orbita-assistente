// Áudio e imagem sob demanda. O bridge guarda, só em memória, o que é preciso para baixar os
// áudios e as imagens recentes. Baixar mesmo, só quando o Helper pede pelos métodos `audio` e
// `image`, e ele só pede depois de a mensagem passar no filtro de escuta (o áudio, com a
// transcrição ligada). Baixar é ler: nada vai ao WhatsApp e a mensagem não fica marcada como vista.
import { randomUUID } from 'node:crypto'
import { createWriteStream } from 'node:fs'
import { chmod, mkdir, rm } from 'node:fs/promises'
import { isAbsolute, join } from 'node:path'
import { Transform, type Readable } from 'node:stream'
import { pipeline } from 'node:stream/promises'
import { ErrorCode, RpcError } from './rpc.ts'

export type MediaKind = 'audio' | 'image'

/** Áudio maior que isto não é baixado (CONTRACTS.md, seção 8). */
export const MAX_AUDIO_SECONDS = 10 * 60
export const MAX_AUDIO_BYTES = 16 * 1024 * 1024
/** Imagem maior que isto não é baixada. Foto do WhatsApp, mesmo em HD, fica bem abaixo. */
export const MAX_IMAGE_BYTES = 16 * 1024 * 1024
/**
 * Quanto um download pode levar. O Helper desiste do pedido em 60 s; o bridge desiste antes, para
 * nunca terminar de gravar um arquivo que já não tem quem apague.
 */
export const MEDIA_DEADLINE_MS = 50_000

/** Onde a mídia está e a chave que a decifra. Só existe na memória do bridge. */
export type MediaLocation = {
  url?: string | null
  directPath?: string | null
  mediaKey?: Uint8Array | null
}

export type MediaRef = {
  media: MediaLocation
  mimeType: string | null
  /** Só no áudio. */
  seconds: number | null
  size: number | null
}

/** Devolve a mídia já decifrada, em pedaços. */
export type MediaDownload = (media: MediaLocation) => Promise<Readable>

/** As mídias recentes de um tipo que ainda dá para baixar. Tem teto: a mais antiga sai. */
export class MediaShelf {
  private readonly refs = new Map<string, MediaRef>()
  private readonly limit: number

  constructor(limit = 200) {
    this.limit = limit
  }

  put(chat: string, id: string, ref: MediaRef): void {
    const key = `${chat}|${id}`
    this.refs.delete(key)
    this.refs.set(key, ref)
    while (this.refs.size > this.limit) {
      const oldest = this.refs.keys().next().value
      if (oldest === undefined) break
      this.refs.delete(oldest)
    }
  }

  get(chat: string, id: string): MediaRef | null {
    return this.refs.get(`${chat}|${id}`) ?? null
  }

  get size(): number {
    return this.refs.size
  }

  clear(): void {
    this.refs.clear()
  }
}

const NAMES: Record<MediaKind, { failed: string; tooBig: string }> = {
  audio: { failed: 'Não consegui baixar o áudio.', tooBig: 'Áudio grande demais.' },
  image: { failed: 'Não consegui baixar a imagem.', tooBig: 'Imagem grande demais.' },
}

/**
 * Baixa a mídia para um arquivo novo em `dir` (pasta `0700`, arquivo `0600`) e devolve o caminho.
 * Quem pediu apaga o arquivo. Se o download falha no meio, o pedaço gravado sai daqui mesmo.
 */
export async function saveMedia(
  kind: MediaKind,
  ref: MediaRef,
  dir: string,
  download: MediaDownload,
  deadlineMs = MEDIA_DEADLINE_MS,
): Promise<string> {
  const names = NAMES[kind]
  const limit = kind === 'audio' ? MAX_AUDIO_BYTES : MAX_IMAGE_BYTES
  if (!isAbsolute(dir)) throw new RpcError(ErrorCode.invalidParams, '“dir” precisa ser um caminho absoluto')
  if (kind === 'audio' && ref.seconds !== null && ref.seconds > MAX_AUDIO_SECONDS) {
    throw new RpcError(ErrorCode.application, 'Áudio com mais de 10 minutos.')
  }
  if (ref.size !== null && ref.size > limit) {
    throw new RpcError(ErrorCode.application, names.tooBig)
  }

  await mkdir(dir, { recursive: true, mode: 0o700 })
  await chmod(dir, 0o700)
  const path = join(dir, `${randomUUID()}${extension(kind, ref.mimeType)}`)
  const signal = AbortSignal.timeout(deadlineMs)
  try {
    const source = await beforeDeadline(download(ref.media), signal, names.failed)
    await pipeline(source, capped(limit, names.tooBig), createWriteStream(path, { mode: 0o600, flags: 'wx' }), { signal })
  } catch (error) {
    await rm(path, { force: true })
    if (error instanceof RpcError) throw error
    // O motivo original pode trazer o endereço da mídia: não sai daqui.
    throw new RpcError(ErrorCode.application, names.failed)
  }
  return path
}

/** O fluxo do download, ou erro se o prazo acabar antes de ele abrir. O que abrir depois é fechado. */
function beforeDeadline(opening: Promise<Readable>, signal: AbortSignal, failed: string): Promise<Readable> {
  return new Promise((resolve, reject) => {
    const expired = () => reject(new RpcError(ErrorCode.application, failed))
    if (signal.aborted) {
      expired()
    } else {
      signal.addEventListener('abort', expired, { once: true })
    }
    opening.then(
      (source) => {
        signal.removeEventListener('abort', expired)
        if (signal.aborted) source.destroy()
        else resolve(source)
      },
      (error) => {
        signal.removeEventListener('abort', expired)
        reject(error)
      },
    )
  })
}

/** Interrompe o download que passa do teto, mesmo que a mensagem tenha declarado um tamanho menor. */
function capped(limit: number, tooBig: string): Transform {
  let total = 0
  return new Transform({
    transform(chunk: Buffer, _encoding, done) {
      total += chunk.length
      if (total > limit) done(new RpcError(ErrorCode.application, tooBig))
      else done(null, chunk)
    },
  })
}

/** A extensão diz ao macOS como abrir o arquivo. Nota de voz do WhatsApp é Ogg Opus; foto, JPEG. */
function extension(kind: MediaKind, mimeType: string | null): string {
  const type = (mimeType ?? '').split(';')[0]!.trim().toLowerCase()
  if (kind === 'image') {
    if (type === 'image/png') return '.png'
    if (type === 'image/webp') return '.webp'
    if (type === 'image/gif') return '.gif'
    if (type === 'image/heic' || type === 'image/heif') return '.heic'
    return '.jpg'
  }
  if (type === 'audio/ogg' || type === 'audio/opus') return '.ogg'
  if (type === 'audio/mp4' || type === 'audio/aac' || type === 'audio/x-m4a') return '.m4a'
  if (type === 'audio/mpeg' || type === 'audio/mp3') return '.mp3'
  if (type === 'audio/wav' || type === 'audio/x-wav') return '.wav'
  if (type === 'audio/amr') return '.amr'
  return '.ogg'
}
