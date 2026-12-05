import Foundation
import OrbitaCore

/// A conferência de uma consulta ao banco, em código, antes de ela sair do Helper: uma instrução
/// só, que começa por um comando de leitura e não traz nada que grave arquivo, trave linha ou
/// segure a conexão.
///
/// É a primeira de três travas. As outras são do conector (`Sidecars/db-query`): o protocolo
/// recusa mais de uma instrução por chamada, e a sessão é aberta só para leitura, então o próprio
/// banco recusa o que gravar.
enum ReadOnlySQL {
    struct Refusal: Error, Equatable {
        let text: String
    }

    /// Por onde uma consulta pode começar.
    static let starts: Set<String> = ["SELECT", "SHOW", "DESCRIBE", "DESC", "EXPLAIN", "WITH"]

    /// Palavras que não aparecem numa leitura. `INTO` cobre `INTO OUTFILE`, `INTO DUMPFILE` e
    /// `REPLACE INTO`; `UPDATE` cobre `FOR UPDATE`.
    static let forbiddenWords = ["INTO", "INSERT", "UPDATE", "DELETE"]
    static let forbiddenPhrases = [#"\bFOR\s+SHARE\b"#, #"\bLOCK\s+IN\s+SHARE\s+MODE\b"#]
    /// Funções que seguram a conexão, pegam trava ou leem arquivo do servidor.
    static let forbiddenFunctions = ["SLEEP", "BENCHMARK", "GET_LOCK", "RELEASE_LOCK", "RELEASE_ALL_LOCKS", "LOAD_FILE"]

    static let rule = "só vale SELECT, SHOW, DESCRIBE, EXPLAIN ou WITH … SELECT"

    /// A consulta pronta para rodar (sem o ponto e vírgula do fim), ou por que ela não roda.
    static func check(_ raw: String) -> Result<String, Refusal> {
        func refuse(_ text: String) -> Result<String, Refusal> { .failure(Refusal(text: text)) }

        var sql = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while sql.hasSuffix(";") { sql = String(sql.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !sql.isEmpty else { return refuse("a consulta veio vazia.") }
        guard sql.count <= TurnOutput.Query.maxSQL else {
            return refuse("a consulta passa de \(TurnOutput.Query.maxSQL) caracteres.")
        }
        guard !sql.unicodeScalars.contains(where: { $0.value < 0x20 && $0 != "\n" && $0 != "\t" && $0 != "\r" }) else {
            return refuse("a consulta tem caractere de controle.")
        }
        // A barra invertida vale coisas diferentes conforme o modo do servidor: fica de fora, para o
        // que é conferido aqui ser o que o banco lê.
        guard !sql.contains("\\") else {
            return refuse("a consulta não pode ter barra invertida (no LIKE, use ESCAPE com outro caractere, como '|').")
        }

        // O esqueleto: a consulta sem o conteúdo dos textos e dos nomes entre aspas.
        var skeleton = ""
        var quote: Character?
        var previous: Character?
        for character in sql {
            if let open = quote {
                if character == open { quote = nil }
                previous = nil
                continue
            }
            switch character {
            case "'", "\"", "`":
                quote = character
                skeleton.append(" ")
            case ";":
                return refuse("uma instrução por consulta: tire o ponto e vírgula do meio.")
            case "#":
                return refuse("a consulta não pode ter comentário.")
            case "-" where previous == "-", "*" where previous == "/":
                return refuse("a consulta não pode ter comentário.")
            default:
                skeleton.append(character)
            }
            previous = character
        }
        guard quote == nil else { return refuse("a consulta tem um texto entre aspas que não fecha.") }

        let upper = skeleton.uppercased()
        let start = upper.drop { $0 == "(" || $0.isWhitespace }.prefix { $0.isLetter }
        guard starts.contains(String(start)) else { return refuse("\(rule).") }

        func has(_ pattern: String) -> Bool {
            upper.range(of: pattern, options: .regularExpression) != nil
        }
        for word in forbiddenWords where has("\\b\(word)\\b") {
            return refuse("a consulta é só de leitura: \(word) não passa (\(rule)).")
        }
        for phrase in forbiddenPhrases where has(phrase) {
            return refuse("a consulta é só de leitura: não pode travar linha.")
        }
        for function in forbiddenFunctions where has("\\b\(function)\\s*\\(") {
            return refuse("a função \(function) não passa numa consulta.")
        }
        return .success(sql)
    }
}
