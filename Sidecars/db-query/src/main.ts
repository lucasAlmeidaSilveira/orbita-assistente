// O conector de banco de dados do Órbita. Um pedido por processo: o Helper manda o JSON pela
// entrada padrão (a conexão e as consultas já conferidas), lê o JSON da saída e o processo acaba.
// Nada é gravado em disco, e a senha não vai para log nem para mensagem de erro.
import { connectMySQL } from './mysql.ts'
import { InvalidRequest, parseRequest, runQueries } from './query.ts'

async function input(): Promise<string> {
  const chunks: Buffer[] = []
  for await (const chunk of process.stdin) chunks.push(chunk as Buffer)
  return Buffer.concat(chunks).toString('utf8')
}

try {
  const request = parseRequest(await input())
  const results = await runQueries(request, connectMySQL)
  process.stdout.write(JSON.stringify({ results }), () => process.exit(0))
} catch (error) {
  process.stderr.write(error instanceof InvalidRequest ? `pedido inválido: ${error.message}\n` : 'o conector falhou\n')
  process.exitCode = 2
}
