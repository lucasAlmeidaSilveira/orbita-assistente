// Log em stderr, sem conteúdo de mensagens. `stdout` é só do JSON-RPC.
import type { ILogger } from 'baileys/lib/Utils/logger.js'

/** `false` depois que o stderr falhou: o Helper saiu sem lê-lo, e o log passa a ser descartado. */
let stderrOpen = true

export function log(text: string): void {
  if (!stderrOpen) return
  try {
    process.stderr.write(`[whatsapp-bridge] ${text}\n`)
  } catch {
    stderrOpen = false
  }
}

/**
 * Trata as falhas do stdio, que só acontecem quando o Helper saiu. Sem isto, escrever no stderr
 * fechado (EPIPE) vira exceção não tratada, cujo aviso escreve no stderr de novo: um laço que ocupa
 * um núcleo inteiro, não deixa a entrada ser lida e prende o processo, órfão, para sempre. O
 * stderr que falha só cala o log; o stdout que falha quer dizer que não há mais com quem falar.
 */
export function guardStdio(onHelperGone: () => void): void {
  process.stderr.on('error', () => {
    stderrOpen = false
  })
  process.stdout.on('error', () => {
    onHelperGone()
  })
}

/**
 * Logger entregue ao Baileys. Os objetos que ele passa podem conter mensagens, nomes e chaves:
 * só o texto fixo de avisos e erros sai, e o resto é descartado.
 */
export function quietLogger(): ILogger {
  const drop = () => {}
  const keep = (level: string) => (object: unknown, message?: string) => {
    const text = typeof message === 'string' ? message : typeof object === 'string' ? object : null
    if (text) log(`baileys ${level}: ${scrub(text.slice(0, 160))}`)
  }
  // Do nível info só passa o que fala da coleção dos contatos ("resyncing critical_unblock_low
  // from v0", "restored state of … from snapshot"): texto fixo, e diz se a agenda chegou.
  const contacts = keep('info')
  const logger: ILogger = {
    level: 'warn',
    child: () => logger,
    trace: drop,
    debug: drop,
    info: (object, message) => {
      const text = typeof message === 'string' ? message : typeof object === 'string' ? object : ''
      if (text.includes('critical_unblock_low')) contacts(object, message)
    },
    warn: keep('aviso'),
    error: keep('erro'),
  }
  return logger
}

/** Tira o que pode identificar alguém num aviso do Baileys: telefones, LIDs e outros números longos. */
export function scrub(text: string): string {
  return text.replace(/\d{5,}/g, '…')
}

/** Nenhuma biblioteca escreve no `stdout` por `console`: quebraria o protocolo e poderia vazar conteúdo. */
export function silenceConsole(): void {
  for (const method of ['log', 'info', 'debug', 'trace', 'warn', 'error', 'dir', 'table'] as const) {
    console[method] = () => {}
  }
}
