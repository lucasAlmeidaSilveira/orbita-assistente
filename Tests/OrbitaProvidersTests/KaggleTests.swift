import Foundation
import Testing
import OrbitaCore
@testable import OrbitaProviders

private typealias JSON = OrderedJSON

/// O que o `claude` manda à portaria, do jeito que a 2.1.348 manda: instruções dele no SYSTEM, avisos
/// entre as falas e as ferramentas com o schema inteiro.
private struct ClaudeRequest {
    var tools = ["Read", "Edit", "Bash"]
    var output: String = #"{"type":"object","additionalProperties":false,"required":["messages","memory"],"properties":{"messages":{"type":"array","items":{"type":"string"}},"memory":{"type":"string","description":"a memória"}}}"#
    var turns: [(id: String, tool: String, input: String, result: String)] = []
    var stream = true

    var data: Data {
        let catalog: [String: String] = [
            "Read": #"{"type":"object","properties":{"limit":{"type":"integer","description":"linhas","exclusiveMinimum":0},"pages":{"type":"string"},"offset":{"type":"integer"},"file_path":{"type":"string","description":"The absolute path"}},"required":["file_path"],"additionalProperties":false}"#,
            "Edit": #"{"type":"object","properties":{"new_string":{"type":"string"},"old_string":{"type":"string"},"file_path":{"type":"string"},"replace_all":{"type":"boolean","default":false}},"required":["file_path","old_string","new_string"]}"#,
            "Bash": #"{"type":"object","properties":{"command":{"type":"string"},"description":{"type":"string"},"timeout":{"type":"number"}},"required":["command"]}"#,
            "WebSearch": #"{"type":"object","properties":{"query":{"type":"string"}},"required":["query"]}"#,
        ]
        var list = tools.map { #"{"name":"\#($0)","description":"A long description for Claude.","input_schema":\#(catalog[$0]!)}"# }
        list.append(#"{"name":"StructuredOutput","description":"Return the output.","input_schema":\#(output)}"#)
        var messages = [
            #"{"role":"user","content":[{"type":"text","text":"<system-reminder>\nVocê é o Claude Code.\n</system-reminder>"},{"type":"text","text":"O pedido do turno."}]}"#,
        ]
        for turn in turns {
            messages.append(#"{"role":"assistant","content":[{"type":"tool_use","id":"\#(turn.id)","name":"\#(turn.tool)","input":\#(turn.input)}]}"#)
            messages.append(#"{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(turn.id)","content":\#(JSON.string(turn.result).encoded)},{"type":"text","text":"<system-reminder>aviso</system-reminder>"}]}"#)
        }
        return Data(#"{"model":"kaggle:m","stream":\#(stream),"max_tokens":32000,"system":[{"type":"text","text":"You are Claude Code."}],"tools":[\#(list.joined(separator: ","))],"messages":[\#(messages.joined(separator: ","))]}"#.utf8)
    }
}

private func dialogue(steps: Int = 20, limits: KaggleDialogue.Limits = .init()) -> KaggleDialogue {
    KaggleDialogue(model: "qwen2.5-coder:14b", system: "Você é Titã.", maxSteps: steps, limits: limits, marker: "resultado-teste")
}

private func answer(_ text: String, reason: String = "stop") -> OllamaAnswer {
    OllamaAnswer(content: text, doneReason: reason, promptTokens: 900, outputTokens: 12)
}

private func texts(_ request: OllamaRequest) throws -> [(role: String, text: String)] {
    (try JSON(request.body)["messages"]?.items ?? []).map { ($0["role"]?.text ?? "", $0["content"]?.text ?? "") }
}

@Suite("Kaggle · JSON na ordem")
struct OrderedJSONTests {
    @Test("Lê e escreve na ordem em que veio, com acento, escape e par de surrogates")
    func order() throws {
        let text = #"{"z":1,"a":[true,false,null,-1.5e3],"m":{"c":"ç \"aspas\" \n \\ 🪐","b":{}}}"#
        #expect(try JSON(text: text).encoded == text)
        #expect(try JSON(text: #"{"a":"\ud83e\ude90 \u00e7 \/"}"#)["a"]?.text == "🪐 ç /")
        #expect(try JSON(text: " { \"a\" : 1 } ").encoded == #"{"a":1}"#)
        // Meio emoji, cortado na saída de um comando: o `claude` manda assim, e o turno não cai por isso.
        #expect(try JSON(text: #"{"a":"x\ud83e"}"#)["a"]?.text == "x\u{FFFD}")
    }

    @Test("O que não é um JSON inteiro é recusado", arguments: [
        "", "{", "{\"a\":1", "{\"a\" 1}", "[1,]", "{\"a\":1} sobra", "'a'", "nul", "```json\n{}\n```", "01", ".5", "1.", "+1", "-",
    ])
    func refused(text: String) {
        #expect(throws: OrderedJSON.Unreadable.self) { try JSON(text: text) }
    }
}

@Suite("Kaggle · a tradução entre o claude e o Ollama")
struct KaggleDialogueTests {
    @Test("Um passo: pensamento antes da ação, só as ferramentas da execução, com os campos que importam")
    func step() throws {
        var dialogue = dialogue()
        let request = try dialogue.request(from: ClaudeRequest().data)
        let body = try JSON(request.body)
        #expect(request.shape == .step)
        #expect(body["model"]?.text == "qwen2.5-coder:14b")
        #expect(body["stream"]?.isTrue == true)
        #expect(body["options"]?["num_ctx"] == .number("32768"))
        let format = try #require(body["format"])
        #expect(format["properties"]?.members?.map(\.key) == ["pensamento", "acao"])
        let actions = try #require(format["properties"]?["acao"]?["anyOf"]?.items)
        #expect(actions.compactMap { $0["properties"]?["ferramenta"]?["const"]?.text } == ["Read", "Edit", "Bash", "entregar"])
        #expect(actions.allSatisfy { $0["properties"]?.members?.map(\.key) == ["ferramenta", "entrada"] })
        let read = try #require(actions.first?["properties"]?["entrada"])
        #expect(read["properties"]?.members?.map(\.key) == ["file_path", "offset", "limit"])
        #expect(read["required"] == .array([.string("file_path")]))
        // Só o que vira gramática: descrição e limite de número ficam de fora.
        #expect(!format.encoded.contains("description") && !format.encoded.contains("exclusiveMinimum"))
        #expect(actions.last?["properties"]?["entrada"]?["properties"]?.members?.map(\.key) == ["messages", "memory"])
    }

    @Test("O modelo recebe as instruções do turno e nunca as do Claude Code")
    func instructions() throws {
        var dialogue = dialogue()
        let lines = try texts(dialogue.request(from: ClaudeRequest().data))
        #expect(lines.map(\.role) == ["system", "user"])
        #expect(lines[0].text.hasPrefix("Você é Titã.\n\n<passos>"))
        #expect(lines[0].text.contains("- Bash: Roda um comando") && !lines[0].text.contains("- Glob:"))
        #expect(lines[1].text == "O pedido do turno.")
        #expect(!lines.contains { $0.text.contains("Claude") || $0.text.contains("system-reminder") })
    }

    @Test("A busca na web não chega ao modelo: quem a roda é o servidor da Anthropic")
    func webSearch() throws {
        var dialogue = dialogue()
        let request = try dialogue.request(from: ClaudeRequest(tools: ["Read", "WebSearch"]).data)
        #expect(!String(decoding: request.body, as: UTF8.self).contains("WebSearch"))
    }

    @Test("Sem ferramentas, a resposta já é a saída do turno, no schema dele")
    func completion() throws {
        var dialogue = dialogue()
        let request = try dialogue.request(from: ClaudeRequest(tools: []).data)
        #expect(request.shape == .output)
        #expect(try JSON(request.body)["format"]?["properties"]?.members?.map(\.key) == ["messages", "memory"])
        #expect(try texts(request)[0].text == "Você é Titã.")
        let reply = try dialogue.reply(answer(#"{"messages":[],"memory":"x"}"#), to: request)
        guard case .tool(_, "StructuredOutput", let input) = reply.content else { Issue.record("não entregou"); return }
        #expect(input["memory"]?.text == "x")
    }

    @Test("O passo volta como chamada de ferramenta, e o histórico leva o que o modelo escreveu, com o resultado marcado")
    func history() throws {
        var dialogue = dialogue()
        let first = try dialogue.request(from: ClaudeRequest().data)
        let written = #"{"pensamento":"ver o arquivo","acao":{"ferramenta":"Read","entrada":{"file_path":"/a.js"}}}"#
        let reply = try dialogue.reply(answer(written), to: first)
        guard case .tool(let id, "Read", let input) = reply.content else { Issue.record("não leu"); return }
        #expect(input.encoded == #"{"file_path":"/a.js"}"#)
        let lines = try texts(dialogue.request(from: ClaudeRequest(turns: [(id, "Read", input.encoded, "1→const a = 1")]).data))
        #expect(lines.map(\.role) == ["system", "user", "assistant", "user"])
        #expect(lines[2].text == written)
        #expect(lines[3].text == "<resultado-teste>\n1→const a = 1\n</resultado-teste>")
    }

    @Test("Os eventos que voltam ao claude formam uma mensagem da API, com os tokens do Ollama")
    func events() throws {
        var dialogue = dialogue()
        let request = try dialogue.request(from: ClaudeRequest().data)
        let reply = try dialogue.reply(answer(#"{"pensamento":"","acao":{"ferramenta":"entregar","entrada":{"messages":["oi"],"memory":""}}}"#), to: request)
        let events = String(decoding: reply.events, as: UTF8.self).components(separatedBy: "\n\n").filter { !$0.isEmpty }
        #expect(events.map { $0.components(separatedBy: "\n")[0] } == [
            "event: message_start", "event: content_block_start", "event: content_block_delta", "event: content_block_stop",
            "event: message_delta", "event: message_stop",
        ])
        let bodies = try events.map { try JSON(text: String($0.components(separatedBy: "\ndata: ")[1])) }
        #expect(bodies[0]["message"]?["usage"]?["input_tokens"] == .number("900"))
        #expect(bodies[1]["content_block"]?["name"]?.text == "StructuredOutput")
        #expect(bodies[2]["delta"]?["partial_json"]?.text == #"{"messages":["oi"],"memory":""}"#)
        #expect(bodies[4]["delta"]?["stop_reason"]?.text == "tool_use")
        #expect(bodies[4]["usage"]?["output_tokens"] == .number("12"))
        #expect(try JSON(reply.json)["content"]?.items?.first?["input"]?["messages"]?.items == [.string("oi")])
    }

    @Test("Nos dois últimos passos só resta entregar")
    func lastSteps() throws {
        let turns = (1...3).map { (id: "t\($0)", tool: "Bash", input: #"{"command":"ls \#($0)"}"#, result: "ok") }
        var dialogue = dialogue(steps: 5)
        let before = try JSON(dialogue.request(from: ClaudeRequest(turns: Array(turns.prefix(2))).data).body)
        #expect(before["format"]?["properties"]?["acao"]?["anyOf"]?.items?.count == 4)
        let request = try dialogue.request(from: ClaudeRequest(turns: turns).data)
        let actions = try JSON(request.body)["format"]?["properties"]?["acao"]?["anyOf"]?.items ?? []
        #expect(actions.compactMap { $0["properties"]?["ferramenta"]?["const"]?.text } == ["entregar"])
        #expect(try texts(request).last?.text.contains("Os passos acabaram") == true)
    }

    @Test("O histórico que não cabe perde os resultados mais antigos, e o último fica inteiro")
    func shrinks() throws {
        var limits = KaggleDialogue.Limits()
        limits.prompt = 14_000
        limits.shrunk = 9_000
        var dialogue = dialogue(limits: limits)
        let turns = (1...4).map { (id: "t\($0)", tool: "Read", input: #"{"file_path":"/\#($0)"}"#, result: String(repeating: "\($0)", count: 3_500)) }
        let request = try dialogue.request(from: ClaudeRequest(turns: turns).data)
        #expect(request.body.count < 16_000)
        let lines = try texts(request).filter { $0.role == "user" }.map(\.text)
        #expect(lines[1].contains(KaggleDialogue.droppedResult) && !lines[1].contains("111"))
        #expect(lines[4].contains(String(repeating: "4", count: 3_500)))
        // O que saiu não volta: o começo do pedido segue igual, e o cache do Ollama vale.
        let next = try dialogue.request(from: ClaudeRequest(turns: Array(turns.prefix(2))).data)
        #expect(try texts(next)[3].text.contains(KaggleDialogue.droppedResult))
    }

    @Test("O resultado comprido perde o meio e diz quanto saiu")
    func longResult() throws {
        var dialogue = dialogue()
        let long = "COMEÇO" + String(repeating: "x", count: 30_000) + "FIM"
        let text = try texts(dialogue.request(from: ClaudeRequest(turns: [("t1", "Bash", "{}", long)]).data)).last?.text ?? ""
        #expect(text.contains("COMEÇO") && text.contains("FIM") && text.contains("bytes cortados aqui"))
        #expect(text.utf8.count < 10_300)
    }

    @Test("O pedido que não cabe na janela é recusado, e não cortado calado")
    func tooLarge() {
        var limits = KaggleDialogue.Limits()
        limits.prompt = 1_000
        var dialogue = dialogue(limits: limits)
        #expect(throws: KaggleDialogue.Failure.tooLarge) { try dialogue.request(from: ClaudeRequest().data) }
    }

    @Test("A resposta que não serve é falha, e nunca consertada", arguments: [
        "Claro! Vou ler o arquivo.", "```json\n{\"pensamento\":\"\"}\n```", #"{"pensamento":"x"}"#, #"{"acao":{"ferramenta":"Read"}}"#,
        #"{"acao":{"ferramenta":"Task","entrada":{}}}"#, #"{"acao":{"ferramenta":"Read","entrada":"/a"}}"#,
    ])
    func invalid(text: String) throws {
        var dialogue = dialogue()
        let request = try dialogue.request(from: ClaudeRequest().data)
        #expect { try dialogue.reply(answer(text), to: request) } throws: { error in
            if case .invalid = error as? KaggleDialogue.Failure { true } else { false }
        }
    }

    @Test("A resposta cortada é falha")
    func truncated() throws {
        var dialogue = dialogue()
        let request = try dialogue.request(from: ClaudeRequest().data)
        #expect(throws: KaggleDialogue.Failure.truncated) { try dialogue.reply(answer(#"{"pensamento":"#, reason: "length"), to: request) }
    }
}

@Suite("Kaggle · a conexão com o notebook")
struct KaggleConnectionTests {
    @Test("O teste diz se responde, se aceita o token e se tem o modelo")
    func check() async throws {
        let ollama = try await FakeOllama.start { _ in .chat("{}") }
        let good = await ollama.connection().check()
        #expect(good.health == .online && good.problem == nil)
        #expect(good.models == ["qwen2.5-coder:14b", "llama3:latest"])
        #expect(ollama.calls.last?.headers["authorization"] == "Bearer \(FakeOllama.token)")
        // Sem a etiqueta, vale `latest`.
        #expect(await ollama.connection(model: "llama3").check().health == .online)

        let wrong = await ollama.connection(token: "outro").check()
        #expect(wrong.health == .offline)
        #expect(wrong.problem == "o notebook recusou o token: confira se ele é igual à secret OLLAMA_TOKEN")
        let missing = await ollama.connection(model: "qwen3:8b").check()
        #expect(missing.problem == "o notebook não tem o modelo qwen3:8b (tem qwen2.5-coder:14b, llama3:latest)")
        #expect(await ollama.connection(token: nil).check().problem == "falta o token do notebook")
    }

    @Test("Os erros do túnel viram frases que dizem o que fazer", arguments: [
        (530, "o túnel não está no ar: a sessão do Kaggle acabou ou mudou de endereço"),
        (502, "o túnel está no ar, mas o proxy ou o Ollama do notebook não respondeu"),
        (404, "o endereço respondeu, mas não é o Ollama do notebook"),
        (302, "o endereço manda para outro lugar: confira se é o do túnel"),
    ])
    func problems(status: Int, text: String) async throws {
        let other = try await FakeOllama.start { _ in .chat("{}") }
        let ollama = try await FakeOllama.serving { _ in .status(status, "<html>", headers: ["Location": other.address + "/api/tags"]) }
        #expect(await ollama.connection().check().problem == text)
        // O token não segue um redirecionamento.
        #expect(other.calls.isEmpty)
    }

    @Test("Com o Kaggle escolhido e respondendo, o turno sai por ele; fora do ar ou sem escolha, pelo Claude")
    func engine() async throws {
        let ollama = try await FakeOllama.start { _ in .chat("{}") }
        #expect(await ollama.connection().engine() == .kaggle(model: "qwen2.5-coder:14b"))
        #expect(await ollama.connection(selected: false).engine() == .claude)
        #expect(await ollama.connection(token: nil).engine() == .claude)
        let calls = ollama.calls.count
        #expect(calls == 1)

        let down = try await FakeOllama.serving { _ in .status(530) }
        let connection = down.connection()
        #expect(await connection.engine() == .claude)
        #expect(connection.status.isFallingBack)
        // O teste de há pouco vale: o próximo turno não espera de novo.
        #expect(await connection.engine() == .claude)
        #expect(down.calls.count == 1)
    }

    @Test("Antes do primeiro pedido, o modelo vai para a GPU com a mesma janela; depois, não")
    func warmUp() async throws {
        let ollama = try await FakeOllama.start { _ in .chat("oi") }
        let connection = ollama.connection()
        let body = Data(#"{"messages":[{"role":"user","content":"x"}]}"#.utf8)
        #expect(try await connection.chat(body, window: .init()).content == "oi")
        #expect(try await connection.chat(body, window: .init()).content == "oi")
        #expect(ollama.calls.map(\.isWarmUp) == [true, false, false])
        #expect(ollama.calls[0].body?["options"]?["num_ctx"] == .number("32768"))
    }

    @Test("Um tropeço do túnel ganha uma segunda tentativa; a falha que fica marca o notebook fora do ar e avisa")
    func retries() async throws {
        let count = Counter()
        let ollama = try await FakeOllama.start { _ in count.next() == 1 ? .status(502) : .chat("agora sim") }
        let body = Data(#"{"messages":[{"role":"user","content":"x"}]}"#.utf8)
        #expect(try await ollama.connection().chat(body, window: .init()).content == "agora sim")

        let half = try await FakeOllama.start { _ in .chat("pela metade", ends: false) }
        let connection = half.connection()
        let told = Counter()
        connection.setOnChange { _ = told.next() }
        await #expect(throws: OllamaProblem("a resposta do notebook parou no meio", isPassing: true)) { try await connection.chat(body, window: .init()) }
        #expect(half.chats.count == 2)
        #expect(connection.status.health == .offline)
        #expect(connection.status.problem == "a resposta do notebook parou no meio")
        for _ in 0..<100 where told.value == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(told.value == 1)
    }

    @Test("O token fica no Keychain: nem o estado, nem a descrição do endereço, nem um erro o mostram")
    func token() async throws {
        let ollama = try await FakeOllama.serving { _ in .status(500, #"{"error":"falhou"}"#) }
        let secrets = InMemorySecretStore()
        let connection = KaggleConnection(secrets: secrets, server: OllamaClient(), pause: { _ in })
        connection.configure(address: ollama.address, model: "m", isSelected: true)
        #expect(!connection.status.hasToken)
        try connection.setToken("segredo-do-notebook")
        #expect(try secrets.secret(for: "kaggle.token") == "segredo-do-notebook")
        let status = await connection.check()
        #expect(status.hasToken && status.problem == "o notebook respondeu 500: falhou")
        #expect(!String(decoding: try JSONEncoder().encode(status), as: UTF8.self).contains("segredo"))
        let endpoint = OllamaEndpoint(address: ollama.address, token: "segredo-do-notebook", model: "m")
        #expect(!"\(endpoint)".contains("segredo") && !String(reflecting: endpoint).contains("segredo"))
        try connection.setToken(nil)
        #expect(!secrets.hasSecret(for: "kaggle.token") && !connection.status.hasToken)
    }

    @Test("O teste que começou antes de trocar o endereço não diz nada do novo")
    func stale() async throws {
        let ollama = try await FakeOllama.serving { _ in
            var reply = FakeOllama.Reply.status(530)
            reply.delay = 0.4
            return reply
        }
        let connection = ollama.connection()
        let check = Task { await connection.check() }
        while ollama.calls.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        connection.configure(address: "https://novo.trycloudflare.com", model: "m", isSelected: true)
        _ = await check.value
        #expect(connection.status.health == .unchecked && connection.status.problem == nil)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func next() -> Int { lock.withLock { count += 1; return count } }
}

@Suite("Kaggle · a portaria da execução")
struct KaggleGateTests {
    private static func post(_ gate: KaggleGate, _ path: String = "/v1/messages", ticket: String? = nil, body: Data = ClaudeRequest().data) async throws -> (Int, String, String) {
        var request = URLRequest(url: try #require(URL(string: gate.address + path)))
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("Bearer \(ticket ?? gate.ticket)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = try #require(response as? HTTPURLResponse)
        return (http.statusCode, http.value(forHTTPHeaderField: "Content-Type") ?? "", String(decoding: data, as: UTF8.self))
    }

    @Test("Com o bilhete, o passo do notebook volta em eventos; sem ele, nada passa")
    func ticket() async throws {
        let ollama = try await FakeOllama.start { _ in .step("Bash", .object(["command": .string("ls")])) }
        let gate = try await KaggleGate.open(dialogue(), connection: ollama.connection())
        defer { gate.close() }
        #expect(gate.address.hasPrefix("http://127.0.0.1:"))
        #expect(gate.ticket.count == 64 && gate.ticket != FakeOllama.token)
        let (refused, _, _) = try await Self.post(gate, ticket: "outro")
        #expect(refused == 401)
        #expect(ollama.calls.isEmpty && gate.failure == nil)

        let (status, type, text) = try await Self.post(gate, "/v1/messages?beta=true")
        #expect(status == 200 && type == "text/event-stream")
        #expect(text.contains(#""name":"Bash""#) && text.contains("event: message_stop"))
        let (plain, kind, json) = try await Self.post(gate, body: ClaudeRequest(stream: false).data)
        #expect(plain == 200 && kind == "application/json")
        #expect(try JSON(text: json)["stop_reason"]?.text == "tool_use")
        #expect(try await Self.post(gate, "/v1/messages/count_tokens").0 == 200)
        #expect(try await Self.post(gate, "/v1/models").0 == 404)
    }

    @Test("A falha volta como 400, que o claude não repete, e o próximo pedido nem sai deste Mac")
    func failure() async throws {
        let ollama = try await FakeOllama.start { _ in .status(530) }
        let gate = try await KaggleGate.open(dialogue(), connection: ollama.connection())
        defer { gate.close() }
        let (status, _, text) = try await Self.post(gate)
        #expect(status == 400 && text.contains("o túnel não está no ar"))
        #expect(gate.failure == .unavailable("o túnel não está no ar: a sessão do Kaggle acabou ou mudou de endereço"))
        let calls = ollama.calls.count
        #expect(try await Self.post(gate).0 == 400)
        #expect(ollama.calls.count == calls)
    }

    @Test("O que o modelo escreveu errado é falha do turno; o que não cabe nele, não")
    func kinds() async throws {
        let ollama = try await FakeOllama.start { _ in .chat("não é JSON") }
        let gate = try await KaggleGate.open(dialogue(), connection: ollama.connection())
        defer { gate.close() }
        #expect(try await Self.post(gate).0 == 400)
        #expect(gate.failure == .invalid("o passo não é um JSON com a ação"))

        var limits = KaggleDialogue.Limits()
        limits.prompt = 100
        let small = try await KaggleGate.open(dialogue(limits: limits), connection: ollama.connection())
        defer { small.close() }
        #expect(try await Self.post(small).0 == 400)
        #expect(small.failure == .unavailable("o pedido não cabe na janela de 32 mil tokens do modelo"))
    }

    @Test("Fechada, a portaria não atende mais")
    func closed() async throws {
        let ollama = try await FakeOllama.start { _ in .chat("{}") }
        let gate = try await KaggleGate.open(dialogue(), connection: ollama.connection())
        gate.close()
        try await Task.sleep(for: .milliseconds(100))
        await #expect(throws: (any Error).self) { try await Self.post(gate) }
    }
}

@Suite("Kaggle · a rota do claude")
struct KaggleRouteTests {
    private static let user = ClaudeCodeUser(home: "/Users/teste", name: "teste", temporaryDirectory: "/var/folders/xy/T/")

    @Test("O claude recebe só o endereço deste Mac e o bilhete da execução, e a reserva fica de fora")
    func environment() {
        let route = KaggleRoute(address: "http://127.0.0.1:5000", ticket: "bilhete", timeout: 900)
        let plain = ClaudeCodeInvocation.environment(maxOutputTokens: 4_000, user: Self.user)
        let gated = ClaudeCodeInvocation.environment(maxOutputTokens: 4_000, user: Self.user, reserveProfile: "default", kaggle: route)
        let added = gated.filter { plain[$0.key] == nil }
        #expect(added["ANTHROPIC_BASE_URL"] == "http://127.0.0.1:5000")
        #expect(added["ANTHROPIC_AUTH_TOKEN"] == "bilhete")
        #expect(added["CLAUDE_CODE_MAX_RETRIES"] == "0")
        #expect(added["API_TIMEOUT_MS"] == "900000" && added["CLAUDE_STREAM_IDLE_TIMEOUT_MS"] == "900000")
        let long = KaggleRoute(address: "http://127.0.0.1:5000", ticket: "bilhete", timeout: 3_600)
        let patient = ClaudeCodeInvocation.environment(maxOutputTokens: nil, user: Self.user, kaggle: long)
        #expect(patient["API_TIMEOUT_MS"] == "3600000" && patient["CLAUDE_STREAM_IDLE_TIMEOUT_MS"] == "1800000")
        #expect(added["ANTHROPIC_PROFILE"] == nil)
        #expect(plain.allSatisfy { gated[$0.key] == $0.value })
        // Sem a rota, nada disso existe: um endereço ou um token tiraria a chamada do plano.
        #expect(!plain.keys.contains { $0.hasPrefix("ANTHROPIC") || $0 == "API_TIMEOUT_MS" })
    }

    @Test("Nem o endereço nem o token do notebook chegam ao processo, e o pedido pelo plano não passa pelo notebook")
    func process() async throws {
        let fake = try await FakeClaude()
        let ollama = try await FakeOllama.start { _ in .chat("{}") }
        let provider = ClaudeCodeProvider(
            workspace: ClaudeCodeWorkspace(folder: fake.workspace), executable: { fake.executable }, user: { .current }, installed: { fake.executable },
            kaggle: ollama.connection()
        )
        struct Blank: Decodable, Sendable {}
        let request = CompletionRequest(model: KaggleStatus.modelID("qwen2.5-coder:14b"), system: "S", user: "U", schema: #"{"type":"object"}"#)
        let completion: Completion<Blank> = try await provider.complete(request, returning: Blank.self)
        #expect(completion.model == "kaggle:qwen2.5-coder:14b")
        let run = try #require(fake.runs.last)
        #expect(run.environment["ANTHROPIC_BASE_URL"]?.hasPrefix("http://127.0.0.1:") == true)
        let everything = run.arguments + run.environment.map { "\($0.key)=\($0.value)" }
        #expect(!everything.contains { $0.contains(FakeOllama.token) || $0.contains(ollama.address) })

        var plan = request
        plan.model = "claude-haiku-5-5"
        let _: Completion<Blank> = try await provider.complete(plan, returning: Blank.self)
        #expect(fake.runs.count { run in run.environment.keys.contains { $0.hasPrefix("ANTHROPIC") } } == 1)
        #expect(ollama.calls.isEmpty)
    }

    @Test("No código, só a conexão lê o token do notebook, e só o cliente do Ollama o põe num pedido")
    func sources() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        var readers: Set<String> = [], senders: Set<String> = []
        for file in try FileManager.default.subpathsOfDirectory(atPath: root.path) where file.hasSuffix(".swift") {
            let text = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            if text.contains("kaggle.token") || text.contains("KaggleConnection.tokenAccount") { readers.insert(file) }
            if file.contains("Kaggle/"), text.contains("forHTTPHeaderField: \"Authorization\"") { senders.insert(file) }
        }
        #expect(readers == ["OrbitaProviders/Kaggle/KaggleConnection.swift"])
        #expect(senders == ["OrbitaProviders/Kaggle/OllamaClient.swift"])
    }

    @Test("Com o plano esgotado, o turno pelo Kaggle sai do mesmo jeito")
    func planExhausted() async throws {
        let fake = try await FakeClaude()
        let ollama = try await FakeOllama.start { _ in .chat("{}") }
        let provider = ClaudeCodeProvider(
            workspace: ClaudeCodeWorkspace(folder: fake.workspace), executable: { throw ProviderError.claudeCodeSignedOut }, user: { .current },
            installed: { fake.executable }, kaggle: ollama.connection()
        )
        struct Blank: Decodable, Sendable {}
        #expect(await provider.engine() == .kaggle(model: "qwen2.5-coder:14b"))
        let _: Completion<Blank> = try await provider.complete(
            CompletionRequest(model: KaggleStatus.modelID("qwen2.5-coder:14b"), system: "S", user: "U", schema: #"{"type":"object"}"#), returning: Blank.self
        )
        #expect(fake.runs.count { !["--version", "auth"].contains($0.arguments.first ?? "") } == 1)
    }
}
