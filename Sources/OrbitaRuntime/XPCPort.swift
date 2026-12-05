import Foundation
import os
import OrbitaCore

/// O que o `RuntimeXPCServer` atende: pedidos e avisos já em JSON. O runtime antigo e a empresa
/// (`Company`) são portas; o servidor não sabe qual está atrás dele.
public protocol XPCPort: Sendable {
    /// Atende um pedido. Devolve a resposta codificada; vazio se ela não pôde ser codificada.
    func respond(to request: Data) async -> Data
    /// Os avisos, em ordem, a partir de agora. Só volta depois de a inscrição valer, para quem
    /// chama não perder o primeiro aviso.
    func pushes() async -> AsyncStream<Data>
}

enum XPCCoding {
    static let log = Logger(subsystem: OrbitaXPC.appBundleID, category: "xpc")

    static func encode(_ response: some Encodable) -> Data {
        do {
            return try OrbitaJSON.encode(response)
        } catch {
            log.error("Resposta não pôde ser codificada")
            return Data()
        }
    }

    /// Os avisos de `updates` em JSON. Encerrar o que sai encerra a leitura do que entra.
    static func stream<Update: Encodable & Sendable>(_ updates: AsyncStream<Update>) -> AsyncStream<Data> {
        let (stream, continuation) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .bufferingNewest(100))
        let task = Task {
            for await update in updates {
                guard let data = try? OrbitaJSON.encode(update) else { continue }
                continuation.yield(data)
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}

extension RuntimeService: XPCPort {
    public nonisolated func respond(to request: Data) async -> Data {
        guard let decoded = try? OrbitaJSON.decode(RuntimeRequest.self, from: request) else {
            return XPCCoding.encode(RuntimeResponse.failure(message: "Pedido em formato desconhecido."))
        }
        return XPCCoding.encode(await handle(decoded))
    }

    public func pushes() async -> AsyncStream<Data> {
        XPCCoding.stream(updates())
    }
}

extension Company: XPCPort {
    public nonisolated func respond(to request: Data) async -> Data {
        guard let decoded = try? OrbitaJSON.decode(CompanyRequest.self, from: request) else {
            return XPCCoding.encode(CompanyResponse.failure(message: "Pedido em formato desconhecido."))
        }
        return XPCCoding.encode(await handle(decoded))
    }

    public func pushes() async -> AsyncStream<Data> {
        XPCCoding.stream(updates())
    }
}
