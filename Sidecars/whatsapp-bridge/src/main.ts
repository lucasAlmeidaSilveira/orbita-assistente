// Ponto de entrada do sidecar. O Helper inicia este processo, fala JSON-RPC pelo stdin/stdout
// e o encerra fechando o stdin.
import { log, silenceConsole } from './log.ts'
import { createMethods, createNotifier } from './methods.ts'
import { RpcServer } from './rpc.ts'
import { takeSessionKey } from './vault.ts'
import { WhatsAppBackend } from './whatsapp.ts'

silenceConsole()
process.on('uncaughtException', (error) => log(`exceção não tratada (${error.name})`))
process.on('unhandledRejection', (reason) => log(`promessa rejeitada (${reason instanceof Error ? reason.name : typeof reason})`))

const key = takeSessionKey(process.env)
if (!key) log('sem ORBITA_SESSION_KEY: connect vai recusar')

let notify: ReturnType<typeof createNotifier> = () => {}
const backend = new WhatsAppBackend(key, (name, params) => notify(name, params))
const server = new RpcServer(createMethods(backend), (line) => process.stdout.write(`${line}\n`))
notify = createNotifier((method, params) => server.notify(method, params))

log('no ar')
await server.listen(process.stdin)
log('stdin fechado; encerrando')
await backend.disconnect(false).catch(() => {})
process.exit(0)
