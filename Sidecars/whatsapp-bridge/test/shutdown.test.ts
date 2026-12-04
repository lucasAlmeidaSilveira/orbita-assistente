// O fim do processo: uma vez só e com prazo, para nunca sobrar um bridge órfão.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { makeShutdown } from '../src/shutdown.ts'

function harness(disconnect: () => Promise<void>, deadlineMs = 30) {
  const events: string[] = []
  const stop = makeShutdown({
    disconnect: () => {
      events.push('disconnect')
      return disconnect()
    },
    exit: (code) => {
      events.push(`exit:${code}`)
    },
    log: (text) => {
      events.push(`log:${text}`)
    },
    deadlineMs,
  })
  return { events, stop }
}

test('encerra uma vez só: desliga o WhatsApp e sai com 0, por mais que chamem', async () => {
  const { events, stop } = harness(async () => {})
  await Promise.all([stop('stdin fechado'), stop('stdout fechado')])
  await stop('de novo')
  assert.deepEqual(events, ['log:stdin fechado; encerrando', 'disconnect', 'exit:0'])
})

test('o WhatsApp que não desliga não prende o processo: sai no prazo', async () => {
  const { events, stop } = harness(() => new Promise<void>(() => {}), 30)
  const started = performance.now()
  await stop('stdin fechado')
  assert.deepEqual(events, ['log:stdin fechado; encerrando', 'disconnect', 'exit:0'])
  assert.ok(performance.now() - started >= 25, 'saiu antes do prazo')
})

test('a falha ao desligar também termina em saída com 0', async () => {
  const sync = harness(() => {
    throw new Error('quebrou antes da promessa')
  })
  await sync.stop('stdin fechado')
  assert.deepEqual(sync.events, ['log:stdin fechado; encerrando', 'disconnect', 'exit:0'])

  const rejected = harness(async () => {
    throw new Error('socket')
  })
  await rejected.stop('stdin fechado')
  assert.deepEqual(rejected.events, ['log:stdin fechado; encerrando', 'disconnect', 'exit:0'])
})
