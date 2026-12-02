// Estado de autenticação do Baileys guardado na pasta cifrada. Substitui o
// `useMultiFileAuthState` da biblioteca, que grava as credenciais em texto puro.
import {
  BufferJSON,
  initAuthCreds,
  makeCacheableSignalKeyStore,
  proto,
  type AuthenticationCreds,
  type AuthenticationState,
  type SignalDataSet,
  type SignalDataTypeMap,
  type SignalKeyStore,
} from 'baileys'
import type { Vault } from './vault.ts'

const CREDS = 'creds'

export type Session = {
  state: AuthenticationState
  saveCreds: () => Promise<void>
  /** Já pareado com um telefone (não precisa de QR). */
  isRegistered: () => boolean
  /** Telefone de um LID, pelo mapa que o Baileys guarda nesta sessão. Consulta local, sem rede. */
  phoneOfLid: (lidUser: string) => Promise<string | null>
}

export async function openSession(vault: Vault): Promise<Session> {
  await vault.open()
  const read = async (name: string): Promise<unknown> => {
    const text = await vault.read(name)
    return text === null ? null : JSON.parse(text, BufferJSON.reviver)
  }
  const write = (name: string, value: unknown) => vault.write(name, JSON.stringify(value, BufferJSON.replacer))

  const creds = ((await read(CREDS)) as AuthenticationCreds | null) ?? initAuthCreds()

  const keys: SignalKeyStore = {
    async get<T extends keyof SignalDataTypeMap>(type: T, ids: string[]) {
      const found: { [id: string]: SignalDataTypeMap[T] } = {}
      await Promise.all(
        ids.map(async (id) => {
          let value = await read(`${type}-${id}`)
          if (type === 'app-state-sync-key' && value) {
            value = proto.Message.AppStateSyncKeyData.fromObject(value as Record<string, unknown>)
          }
          if (value !== null) found[id] = value as SignalDataTypeMap[T]
        }),
      )
      return found
    },
    async set(data: SignalDataSet) {
      const jobs: Promise<void>[] = []
      for (const [type, entries] of Object.entries(data)) {
        for (const [id, value] of Object.entries(entries ?? {})) {
          const name = `${type}-${id}`
          jobs.push(value ? write(name, value) : vault.remove(name))
        }
      }
      await Promise.all(jobs)
    },
  }

  return {
    state: { creds, keys: makeCacheableSignalKeyStore(keys) },
    saveCreds: () => write(CREDS, creds),
    isRegistered: () => creds.me !== undefined,
    phoneOfLid: async (lidUser) => {
      const name = `${lidUser}_reverse`
      const found = (await keys.get('lid-mapping', [name]))[name]
      return typeof found === 'string' && found !== '' ? found : null
    },
  }
}
