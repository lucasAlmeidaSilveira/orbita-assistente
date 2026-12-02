// Log em stderr, sem conteúdo de mensagens. `stdout` é só do JSON-RPC.
import type { ILogger } from 'baileys/lib/Utils/logger.js'

export function log(text: string): void {
  process.stderr.write(`[whatsapp-bridge] ${text}\n`)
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
  const logger: ILogger = {
    level: 'warn',
    child: () => logger,
    trace: drop,
    debug: drop,
    info: drop,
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
