// Ponto de entrada do sidecar. O Helper inicia este processo, fala JSON-RPC pelo stdin/stdout
// e o encerra fechando o stdin. Se o Helper sumir sem fechar (morto ou caído), o stdout quebra e o
// bridge sai do mesmo jeito: ninguém mais encerraria este processo.
import { guardStdio, log, silenceConsole } from './log.ts'
import { createMethods, createNotifier } from './methods.ts'
import { RpcServer } from './rpc.ts'
import { makeShutdown } from './shutdown.ts'
import { takeSessionKey } from './vault.ts'
import { WhatsAppBackend } from './whatsapp.ts'

silenceConsole()
// Antes da primeira escrita: o stdio pode já estar fechado quando o processo nasce.
guardStdio(() => void shutdown('stdout fechado'))
process.on('uncaughtException', (error) => log(`exceção não tratada (${error.name})`))
process.on('unhandledRejection', (reason) => log(`promessa rejeitada (${reason instanceof Error ? reason.name : typeof reason})`))

const key = takeSessionKey(process.env)
if (!key) log('sem ORBITA_SESSION_KEY: connect vai recusar')

let notify: ReturnType<typeof createNotifier> = () => {}
const backend = new WhatsAppBackend(key, (name, params) => notify(name, params))
const server = new RpcServer(createMethods(backend), (line) => process.stdout.write(`${line}\n`))
notify = createNotifier((method, params) => server.notify(method, params))
const shutdown = makeShutdown({ disconnect: () => backend.disconnect(false), exit: (code) => process.exit(code), log })

log('no ar')
await server.listen(process.stdin)
await shutdown('stdin fechado')
