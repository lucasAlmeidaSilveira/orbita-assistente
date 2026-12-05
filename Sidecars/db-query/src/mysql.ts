// A conexão de verdade, pelo driver mysql2. Uma instrução por chamada (o protocolo recusa mais de
// uma), com TLS sempre que o servidor aceita.
import mysql from 'mysql2'
import type { Connection, ConnectionOptions } from 'mysql2'
import type { Connect, Request, Session } from './query.ts'

/** Os bancos da AWS têm o certificado conferido contra as autoridades dela; os outros usam TLS sem conferir o nome. */
export function tlsFor(host: string): ConnectionOptions['ssl'] {
  return /\.rds\.amazonaws\.com(\.cn)?$/i.test(host) ? 'Amazon RDS' : { rejectUnauthorized: false }
}

function options(request: Request, ssl: ConnectionOptions['ssl'] | undefined): ConnectionOptions {
  const base: ConnectionOptions = {
    host: request.host,
    port: request.port,
    user: request.user,
    password: request.password,
    database: request.database,
    connectTimeout: request.connectTimeoutMs,
    charset: 'utf8mb4',
    // Uma instrução por chamada: o servidor recusa o resto.
    multipleStatements: false,
    dateStrings: true,
    supportBigNumbers: true,
    bigNumberStrings: true,
    rowsAsArray: true,
  }
  return ssl === undefined ? base : { ...base, ssl }
}

function open(request: Request, ssl: ConnectionOptions['ssl'] | undefined): Promise<Connection> {
  return new Promise((resolve, reject) => {
    const connection = mysql.createConnection(options(request, ssl))
    // Um erro depois de fechada não derruba o processo.
    connection.on('error', () => {})
    connection.connect((error) => {
      if (error) {
        connection.destroy()
        reject(error)
      } else {
        resolve(connection)
      }
    })
  })
}

function session(connection: Connection): Session {
  return {
    command: (sql) => new Promise((resolve, reject) => {
      connection.query(sql, (error) => (error ? reject(error) : resolve()))
    }),
    stream: (sql, onColumns, onRow) => new Promise((resolve, reject) => {
      let stopped = false
      const query = connection.query({ sql, rowsAsArray: true })
      query.on('error', (error) => { if (!stopped) reject(error) })
      // O driver entrega a lista das colunas, embora o tipo dele diga uma só.
      query.on('fields', (fields: unknown) => {
        const list = (Array.isArray(fields) ? fields : [fields]) as { name: string }[]
        onColumns(list.map((field) => field.name))
      })
      query.on('result', (row) => {
        if (stopped || !Array.isArray(row)) return
        if (!onRow(row)) {
          // Já tem o que cabe: a conexão fecha sem ler o resto.
          stopped = true
          connection.destroy()
          resolve()
        }
      })
      query.on('end', () => { if (!stopped) resolve() })
    }),
    close: () => connection.destroy(),
  }
}

/** Conecta com TLS; um servidor fora da AWS que não tem TLS é tentado de novo sem. */
export const connectMySQL: Connect = async (request) => {
  const ssl = tlsFor(request.host)
  try {
    return session(await open(request, ssl))
  } catch (error) {
    const code = typeof error === 'object' && error !== null && 'code' in error ? (error as { code: unknown }).code : undefined
    if (code === 'HANDSHAKE_NO_SSL_SUPPORT' && ssl !== 'Amazon RDS') return session(await open(request, undefined))
    throw error
  }
}
