// O pendente do WhatsApp: o que chegou enquanto o bridge estava fora do ar (Mac dormindo, app
// fechado, reinício). Ao conectar, o servidor diz quanto há (`offline_preview`), entrega em lotes
// de 100, cada um pedido pelo cliente, e no fim manda `<ib><offline/></ib>`. O Baileys pede só o
// primeiro lote: com mais de 100 pendentes a entrega nunca termina, e toda mensagem nova fica
// presa atrás dela até a próxima reconexão (Baileys #2960). Aqui o próximo lote é pedido até o
// servidor avisar que acabou.
//
// É o único `sendNode` do bridge, e ele só manda este pedido: é leitura (pede o que já é deste
// dispositivo) e não muda nada na conta nem nas conversas. Um teste trava isso.
import { getBinaryNodeChild, type BinaryNode } from 'baileys'

/** O pedido do próximo lote, igual ao que o Baileys manda para o primeiro. */
export const NEXT_BATCH: BinaryNode = {
  tag: 'ib',
  attrs: {},
  content: [{ tag: 'offline_batch', attrs: { count: '100' } }],
}

/** A cada quanto pedir o próximo lote, enquanto o servidor não avisa que terminou. */
export const BATCH_EVERY_MS = 3_000
/** Pedidos mínimos antes de desistir (2 minutos), para uma prévia pequena ou sem contagem. */
const MIN_REQUESTS = 40

/** O que o pendente usa do socket do Baileys. */
export type BacklogSocket = {
  ws: { on: (event: string, listener: (node: BinaryNode) => void) => unknown }
  sendNode: (node: BinaryNode) => Promise<void>
  end: (error: Error | undefined) => Promise<void>
}

export type BacklogOptions = {
  /** `false` quando este socket já não é o do bridge (caiu, reconectou ou foi encerrado). */
  isCurrent: () => boolean
  log: (text: string) => void
  everyMs?: number
  /** Repete `run` a cada `ms` e devolve como parar. Os testes trocam pelo relógio deles. */
  every?: (run: () => void, ms: number) => () => void
}

/**
 * Pede os lotes seguintes do pendente deste socket até o fim. Sem o fim depois de muitos pedidos,
 * encerra o socket: o bridge reconecta e o servidor recomeça a entrega do que ainda falta.
 */
export function drainBacklog(socket: BacklogSocket, options: BacklogOptions): void {
  const every = options.every ?? repeat
  let started = false
  let done = false
  let asked = 0
  let stop = () => {}
  const finish = () => {
    stop()
    stop = () => {}
  }

  socket.ws.on('CB:ib,,offline_preview', (node) => {
    if (started || done) return
    started = true
    const preview = getBinaryNodeChild(node, 'offline_preview')
    const total = count(preview?.attrs.count)
    options.log(`pendente: ${total ?? '?'} itens (${count(preview?.attrs.message) ?? '?'} mensagens)`)
    const limit = Math.max(MIN_REQUESTS, Math.ceil((total ?? 0) / 50) + 20)
    stop = every(() => {
      if (done || !options.isCurrent()) return finish()
      if (asked >= limit) {
        finish()
        options.log(`o pendente não terminou em ${asked + 1} lotes; reconectando`)
        void socket.end(new Error('pendente sem fim')).catch(() => {})
        return
      }
      asked += 1
      socket.sendNode(NEXT_BATCH).catch(() => {})
    }, options.everyMs ?? BATCH_EVERY_MS)
  })

  socket.ws.on('CB:ib,,offline', (node) => {
    if (done) return
    done = true
    finish()
    const handled = count(getBinaryNodeChild(node, 'offline')?.attrs.count)
    // O primeiro lote é o que o Baileys pediu ao ver a prévia; os outros, daqui.
    options.log(`pendente entregue: ${handled ?? '?'} itens em ${started ? asked + 1 : 0} lotes`)
  })
}

function count(value: string | undefined): number | null {
  const parsed = Number(value)
  return value !== undefined && Number.isInteger(parsed) && parsed >= 0 ? parsed : null
}

function repeat(run: () => void, ms: number): () => void {
  const timer = setInterval(run, ms)
  timer.unref()
  return () => clearInterval(timer)
}
