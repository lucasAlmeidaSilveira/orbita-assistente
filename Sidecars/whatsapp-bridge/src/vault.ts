// Pasta cifrada da sessão. Cada entrada vira um arquivo AES-256-GCM; o nome do arquivo é um
// HMAC do nome da entrada, porque os nomes do Baileys carregam números de telefone.
import { createCipheriv, createDecipheriv, createHmac, hkdfSync, randomBytes } from 'node:crypto'
import { mkdir, readFile, rename, rm, writeFile } from 'node:fs/promises'
import { join } from 'node:path'

const IV_BYTES = 12
const TAG_BYTES = 16

export class Vault {
  private readonly folder: string
  private readonly cipherKey: Buffer
  private readonly nameKey: Buffer
  /** Uma escrita por vez em cada arquivo, na ordem em que foram pedidas. */
  private readonly queues = new Map<string, Promise<void>>()

  /** @param key 32 bytes. Vem do Keychain pelo Helper; o bridge nunca a grava. */
  constructor(folder: string, key: Buffer) {
    if (key.length !== 32) throw new Error('A chave da sessão precisa ter 32 bytes')
    this.folder = folder
    this.cipherKey = Buffer.from(hkdfSync('sha256', key, Buffer.alloc(0), 'orbita/sessao/conteudo', 32))
    this.nameKey = Buffer.from(hkdfSync('sha256', key, Buffer.alloc(0), 'orbita/sessao/nomes', 32))
  }

  async open(): Promise<void> {
    await mkdir(this.folder, { recursive: true, mode: 0o700 })
  }

  /** Devolve o conteúdo, ou `null` se a entrada não existe ou não abre com esta chave. */
  async read(name: string): Promise<string | null> {
    const file = this.fileName(name)
    await this.queues.get(file)
    let sealed: Buffer
    try {
      sealed = await readFile(join(this.folder, file))
    } catch {
      return null
    }
    if (sealed.length < IV_BYTES + TAG_BYTES) return null
    try {
      const decipher = createDecipheriv('aes-256-gcm', this.cipherKey, sealed.subarray(0, IV_BYTES))
      decipher.setAAD(Buffer.from(file))
      decipher.setAuthTag(sealed.subarray(IV_BYTES, IV_BYTES + TAG_BYTES))
      const plain = Buffer.concat([decipher.update(sealed.subarray(IV_BYTES + TAG_BYTES)), decipher.final()])
      return plain.toString('utf8')
    } catch {
      return null
    }
  }

  write(name: string, content: string): Promise<void> {
    const file = this.fileName(name)
    return this.enqueue(file, async () => {
      const iv = randomBytes(IV_BYTES)
      const cipher = createCipheriv('aes-256-gcm', this.cipherKey, iv)
      // O nome entra na autenticação: um arquivo trocado de lugar não abre.
      cipher.setAAD(Buffer.from(file))
      const body = Buffer.concat([cipher.update(content, 'utf8'), cipher.final()])
      const sealed = Buffer.concat([iv, cipher.getAuthTag(), body])
      const target = join(this.folder, file)
      const temporary = `${target}.${randomBytes(4).toString('hex')}.tmp`
      await writeFile(temporary, sealed, { mode: 0o600 })
      await rename(temporary, target)
    })
  }

  remove(name: string): Promise<void> {
    const file = this.fileName(name)
    return this.enqueue(file, () => rm(join(this.folder, file), { force: true }))
  }

  /** Apaga a pasta inteira ("Desconectar"). */
  async wipe(): Promise<void> {
    await Promise.allSettled([...this.queues.values()])
    await rm(this.folder, { recursive: true, force: true })
  }

  private fileName(name: string): string {
    return `${createHmac('sha256', this.nameKey).update(name).digest('hex').slice(0, 40)}.enc`
  }

  private enqueue(file: string, job: () => Promise<void>): Promise<void> {
    const next = (this.queues.get(file) ?? Promise.resolve()).catch(() => {}).then(job)
    this.queues.set(file, next)
    void next.catch(() => {}).finally(() => {
      if (this.queues.get(file) === next) this.queues.delete(file)
    })
    return next
  }
}

/** Lê a chave (base64, 32 bytes) da variável de ambiente e a tira do ambiente do processo. */
export function takeSessionKey(env: NodeJS.ProcessEnv, name = 'ORBITA_SESSION_KEY'): Buffer | null {
  const value = env[name]
  delete env[name]
  if (!value) return null
  const key = Buffer.from(value, 'base64')
  return key.length === 32 ? key : null
}
