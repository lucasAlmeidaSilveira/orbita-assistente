// O fim do processo: uma vez só e com prazo.

/** Quanto o encerramento espera o WhatsApp desligar antes de sair mesmo assim. */
export const SHUTDOWN_DEADLINE_MS = 3_000

export type ShutdownOptions = {
  disconnect: () => Promise<void>
  exit: (code: number) => void
  log: (text: string) => void
  deadlineMs?: number
}

/**
 * Encerra o bridge: desliga o WhatsApp e sai com código 0. Chamar de novo (stdin e stdout fecham
 * juntos quando o Helper morre) não repete nada. O prazo garante a saída mesmo que a conexão não
 * feche: depois que o Helper saiu, ninguém mais encerraria este processo.
 */
export function makeShutdown(options: ShutdownOptions): (reason: string) => Promise<void> {
  let running: Promise<void> | null = null
  return (reason) => {
    if (!running) running = run(options, reason)
    return running
  }
}

async function run(options: ShutdownOptions, reason: string): Promise<void> {
  options.log(`${reason}; encerrando`)
  let timer: NodeJS.Timeout | undefined
  const deadline = new Promise<void>((resolve) => {
    timer = setTimeout(resolve, options.deadlineMs ?? SHUTDOWN_DEADLINE_MS)
  })
  const disconnecting = Promise.resolve()
    .then(() => options.disconnect())
    .catch(() => {})
  await Promise.race([disconnecting, deadline])
  clearTimeout(timer)
  options.exit(0)
}
