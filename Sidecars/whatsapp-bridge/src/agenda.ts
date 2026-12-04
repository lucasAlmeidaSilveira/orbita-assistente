// A agenda do bridge: quem é quem, por nome. Os nomes salvos no telefone só chegam uma vez, logo
// depois de ler o QR (e quando mudam); sem guardar, sumiriam a cada vez que o bridge reinicia.
// Fica cifrada na pasta da sessão, ao lado dela, e sai junto quando a sessão é apagada.
// Só nomes e números: mensagem nenhuma vem para cá.
import type { Vault } from './vault.ts'

/** Nome da entrada na pasta da sessão. Não colide com os do Baileys (`creds`, `session-…`, `pre-key-…`). */
export const AGENDA_ENTRY = 'orbita-agenda'

export type Person = {
  /** O nome salvo na agenda do telefone. */
  saved: string | null
  /** O nome que a pessoa pôs no perfil (ou o da empresa verificada). */
  profile: string | null
  /** Já houve conversa direta com ela: aparece na lista mesmo sem nome salvo. */
  direct: boolean
}

export type Learned = { saved?: string | null; profile?: string | null; direct?: boolean }

/** Quem a lista de conversas consulta para dar nome às conversas diretas. */
export interface People {
  /** O nome para mostrar: o salvo, senão o do perfil. */
  nameOf(id: string): string | null
  /** Todos os nomes conhecidos, para a busca achar por qualquer um. */
  namesOf(id: string): string[]
  /** Quem vira conversa na lista mesmo sem mensagem recente: salvo na agenda ou com conversa direta. */
  listed(): Iterable<string>
}

export class Agenda implements People {
  private readonly people = new Map<string, Person>()
  private readonly cap: number
  private readonly delayMs: number
  private vault: Vault | null = null
  private timer: NodeJS.Timeout | null = null

  /** @param delayMs quanto esperar depois da última mudança para gravar: um lote, não uma escrita por contato. */
  constructor(options: { cap?: number; delayMs?: number } = {}) {
    this.cap = options.cap ?? 10_000
    this.delayMs = options.delayMs ?? 5_000
  }

  /** Passa a gravar nesta pasta e troca o que sabe pelo que ela guarda. O pendente vai antes para a anterior. */
  async open(vault: Vault): Promise<void> {
    await this.flush()
    this.vault = vault
    this.people.clear()
    const text = await vault.read(AGENDA_ENTRY)
    if (text !== null) this.load(text)
  }

  /** Grava agora o que está pendente. */
  async flush(): Promise<void> {
    if (!this.timer) return
    clearTimeout(this.timer)
    this.timer = null
    await this.vault?.write(AGENDA_ENTRY, this.serialize()).catch(() => {})
  }

  /** Esquece tudo sem gravar: a sessão foi apagada e a pasta vai junto. */
  forget(): void {
    if (this.timer) clearTimeout(this.timer)
    this.timer = null
    this.vault = null
    this.people.clear()
  }

  /** Junta o que se soube de alguém. Devolve `true` se mudou alguma coisa. */
  learn(id: string, learned: Learned): boolean {
    const saved = clean(learned.saved)
    const profile = clean(learned.profile)
    const current = this.people.get(id)
    const next: Person = {
      saved: saved ?? current?.saved ?? null,
      profile: profile ?? current?.profile ?? null,
      direct: (learned.direct ?? false) || (current?.direct ?? false),
    }
    if (!current && next.saved === null && next.profile === null && !next.direct) return false
    if (current && current.saved === next.saved && current.profile === next.profile && current.direct === next.direct) return false
    this.people.set(id, next)
    if (!current && this.people.size > this.cap) this.evict()
    this.schedule()
    return true
  }

  /** O WhatsApp contou o telefone de um LID: o que se sabia pelo LID passa para o telefone. */
  rekey(from: string, to: string): void {
    if (from === to) return
    const person = this.people.get(from)
    if (!person) return
    this.people.delete(from)
    const current = this.people.get(to)
    this.people.set(to, {
      saved: current?.saved ?? person.saved,
      profile: current?.profile ?? person.profile,
      direct: person.direct || (current?.direct ?? false),
    })
    this.schedule()
  }

  nameOf(id: string): string | null {
    const person = this.people.get(id)
    return person?.saved ?? person?.profile ?? null
  }

  namesOf(id: string): string[] {
    const person = this.people.get(id)
    return [person?.saved, person?.profile].filter((name): name is string => typeof name === 'string')
  }

  *listed(): Iterable<string> {
    for (const [id, person] of this.people) {
      if (person.saved !== null || person.direct) yield id
    }
  }

  /** Quantos nomes salvos no telefone a agenda tem. Zero numa sessão antiga quer dizer que eles se perderam. */
  get savedCount(): number {
    let count = 0
    for (const person of this.people.values()) if (person.saved !== null) count += 1
    return count
  }

  get size(): number {
    return this.people.size
  }

  serialize(): string {
    const rows = [...this.people].map(([id, person]) => [id, person.saved, person.profile, person.direct ? 1 : 0])
    return JSON.stringify({ v: 1, people: rows })
  }

  private load(text: string): void {
    let parsed: unknown
    try {
      parsed = JSON.parse(text)
    } catch {
      return
    }
    const rows = (parsed as { people?: unknown } | null)?.people
    if (!Array.isArray(rows)) return
    for (const row of rows) {
      if (!Array.isArray(row) || typeof row[0] !== 'string' || row[0] === '') continue
      const person: Person = { saved: clean(row[1]), profile: clean(row[2]), direct: row[3] === 1 }
      if (person.saved === null && person.profile === null && !person.direct) continue
      this.people.set(row[0], person)
      if (this.people.size >= this.cap) break
    }
  }

  private schedule(): void {
    if (!this.vault || this.timer) return
    this.timer = setTimeout(() => void this.flush(), this.delayMs)
    this.timer.unref()
  }

  /**
   * Passou do teto: sai primeiro quem só tem o nome do perfil (gente de grupo), depois quem não está
   * salvo, e por último o mais antigo. A agenda do telefone é a última coisa a sair.
   */
  private evict(): void {
    const tiers: ((person: Person) => boolean)[] = [
      (person) => person.saved === null && !person.direct,
      (person) => person.saved === null,
      () => true,
    ]
    for (const tier of tiers) {
      for (const [id, person] of this.people) {
        if (this.people.size <= this.cap) return
        if (tier(person)) this.people.delete(id)
      }
    }
  }
}

/** Nome vazio ou só com espaços não vale; nome enorme é cortado. */
function clean(value: unknown): string | null {
  if (typeof value !== 'string') return null
  const trimmed = value.trim()
  return trimmed === '' ? null : trimmed.slice(0, 120)
}
