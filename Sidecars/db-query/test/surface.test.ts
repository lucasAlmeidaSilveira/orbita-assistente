// O conector é somente leitura por construção. Estes testes travam isso: o código não escreve
// nenhuma instrução que grave, e a conexão não aceita mais de uma instrução por chamada. Não desative.
import assert from 'node:assert/strict'
import { readFileSync, readdirSync } from 'node:fs'
import { join } from 'node:path'
import { test } from 'node:test'
import { READ_ONLY } from '../src/query.ts'

const root = join(import.meta.dirname, '..')
const sources = readdirSync(join(root, 'src'), { recursive: true, encoding: 'utf8' })
  .filter((file) => file.endsWith('.ts'))
  .map((file) => ({ file, text: readFileSync(join(root, 'src', file), 'utf8') }))

test('nenhum arquivo do conector escreve uma instrução que grave', () => {
  const writes = /\b(INSERT|UPDATE|DELETE|REPLACE|DROP|ALTER|CREATE|TRUNCATE|RENAME|GRANT|REVOKE|CALL|LOAD DATA)\b/
  for (const { file, text } of sources) {
    assert.ok(!writes.test(text), `${file} tem uma instrução que grava`)
  }
})

test('a sessão é só de leitura, e READ WRITE não aparece em lugar nenhum', () => {
  assert.deepEqual([...READ_ONLY], ['SET SESSION TRANSACTION READ ONLY', 'START TRANSACTION READ ONLY'])
  for (const { file, text } of sources) {
    assert.ok(!/READ\s+WRITE/i.test(text), `${file} abre a sessão para escrita`)
  }
})

test('a conexão recusa mais de uma instrução por chamada', () => {
  const mysql = sources.find((source) => source.file === 'mysql.ts')
  assert.ok(mysql)
  assert.ok(/multipleStatements:\s*false/.test(mysql.text))
  for (const { file, text } of sources) {
    assert.ok(!/multipleStatements:\s*true/.test(text), `${file} liga multipleStatements`)
  }
})

test('o conector não grava em disco nem abre outro processo', () => {
  for (const { file, text } of sources) {
    assert.ok(!/node:(fs|child_process)/.test(text), `${file} usa disco ou outro processo`)
  }
})
