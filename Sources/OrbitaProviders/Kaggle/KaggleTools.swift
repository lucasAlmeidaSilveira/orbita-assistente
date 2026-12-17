import Foundation

/// As ferramentas do Claude Code que o modelo do Kaggle usa, com a descrição curta em português e só os
/// campos que importam. As descrições originais, feitas para o Claude, passam de 20 mil caracteres. É
/// lista do que entra: uma ferramenta que não está aqui não chega ao modelo. A busca na web fica de
/// fora porque quem a roda é o servidor da Anthropic.
enum KaggleTools {
    struct Tool: Sendable {
        let name: String
        let use: String
        /// Os campos, na ordem em que o modelo escreve, cada um com o que é.
        let fields: KeyValuePairs<String, String>
    }

    /// A ferramenta com que o Claude Code recebe a saída final, e o nome dela para o modelo.
    static let output = "StructuredOutput"
    static let deliver = "entregar"

    static let all: [Tool] = [
        Tool(name: "Glob", use: "Acha arquivos pelo nome.", fields: [
            "pattern": "padrão, como **/*.ts", "path": "pasta onde procurar, caminho absoluto",
        ]),
        Tool(name: "Grep", use: "Procura um texto (expressão regular) dentro dos arquivos. Use antes de ler arquivo grande.", fields: [
            "pattern": "expressão regular", "path": "pasta ou arquivo, caminho absoluto", "glob": "filtro de arquivos, como *.swift",
            "output_mode": "content mostra as linhas; files_with_matches, só os arquivos", "-n": "true para numerar as linhas",
            "-C": "quantas linhas em volta", "-i": "true para ignorar maiúsculas", "head_limit": "máximo de resultados",
        ]),
        Tool(name: "Read", use: "Lê um arquivo, ou um trecho dele. O arquivo grande vem em páginas.", fields: [
            "file_path": "caminho absoluto do arquivo", "offset": "linha em que o trecho começa", "limit": "quantas linhas",
        ]),
        Tool(name: "Edit", use: "Troca um trecho de um arquivo que você já leu neste turno.", fields: [
            "file_path": "caminho absoluto", "old_string": "o trecho atual, idêntico ao arquivo, com espaços e sem o número da linha",
            "new_string": "o trecho novo", "replace_all": "true para trocar todas as ocorrências",
        ]),
        Tool(name: "Write", use: "Cria um arquivo, ou troca um inteiro. Para mudar parte de um arquivo, use Edit.", fields: [
            "file_path": "caminho absoluto", "content": "o conteúdo inteiro",
        ]),
        Tool(name: "Bash", use: "Roda um comando no terminal.", fields: [
            "command": "o comando; comece com cd <pasta> && …, porque cada um começa numa pasta vazia",
            "timeout": "prazo em milissegundos, até 600000",
        ]),
        Tool(name: "WebFetch", use: "Abre uma página da web e responde uma pergunta sobre ela.", fields: [
            "url": "endereço completo, com https", "prompt": "o que você quer saber da página",
        ]),
    ]

    static func tool(_ name: String) -> Tool? { all.first { $0.name == name } }

    /// O schema de uma ferramenta com só os campos da lista, na ordem dela, e sem o que não vira
    /// gramática (descrições, limites, formatos).
    static func schema(of tool: Tool, from original: OrderedJSON) -> OrderedJSON {
        let properties = original["properties"]
        let required = Set((original["required"]?.items ?? []).compactMap(\.text))
        let fields = tool.fields.compactMap { field in properties?[field.key].map { OrderedJSON.Member(key: field.key, value: clean($0)) } }
        return .object([
            "type": .string("object"),
            "properties": .object(fields),
            "required": .array(fields.map(\.key).filter(required.contains).map(OrderedJSON.string)),
        ])
    }

    /// Só o que a gramática do Ollama usa.
    static func clean(_ schema: OrderedJSON) -> OrderedJSON {
        guard case .object(let members) = schema else { return schema }
        return .object(members.compactMap { member in
            switch member.key {
            case "type", "enum", "const", "required":
                return member
            case "additionalProperties":
                return member.value == .bool(false) ? member : nil
            case "properties":
                let fields = (member.value.members ?? []).map { OrderedJSON.Member(key: $0.key, value: clean($0.value)) }
                return OrderedJSON.Member(key: member.key, value: .object(fields))
            case "items":
                return OrderedJSON.Member(key: member.key, value: clean(member.value))
            case "anyOf", "oneOf":
                return OrderedJSON.Member(key: member.key, value: .array((member.value.items ?? []).map(clean)))
            default:
                return nil
            }
        })
    }
}
