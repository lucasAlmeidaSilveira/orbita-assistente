import Foundation
import os
import OrbitaCore

/// Canal de linhas com um sidecar: o que ele escreve no `stdout`, e como escrever no `stdin` dele.
/// Nos testes é um par de filas em memória; no Helper é um processo de verdade.
public struct SidecarChannel: Sendable {
    /// Uma linha por mensagem. Termina quando o processo sai.
    public let lines: AsyncStream<Data>
    public let send: @Sendable (Data) throws -> Void
    /// Encerra o sidecar (fecha o `stdin`; ele sai sozinho).
    public let close: @Sendable () -> Void

    public init(lines: AsyncStream<Data>, send: @escaping @Sendable (Data) throws -> Void, close: @escaping @Sendable () -> Void) {
        self.lines = lines
        self.send = send
        self.close = close
    }
}

/// Sobe uma cópia nova do sidecar. Chamado de novo a cada reinício.
public typealias SidecarLauncher = @Sendable () throws -> SidecarChannel

public enum SidecarError: Error, Sendable, Equatable, LocalizedError {
    /// O processo saiu ou o canal foi fechado.
    case closed
    case timeout(method: String)
    case rpc(code: Int, message: String)
    case badReply
    /// O sidecar não está no ar agora (caiu e ainda não voltou, ou nunca subiu).
    case notRunning
    case launchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .closed: "A ponte do WhatsApp encerrou no meio do pedido."
        case .timeout: "A ponte do WhatsApp não respondeu a tempo."
        case .rpc(_, let message): message
        case .badReply: "A ponte do WhatsApp respondeu em um formato desconhecido."
        case .notRunning: "A ponte do WhatsApp não está no ar. Tentando subir de novo."
        case .launchFailed(let reason): "Não consegui iniciar a ponte do WhatsApp: \(reason)"
        }
    }
}

/// Lança um sidecar como processo filho, falando por `stdin`/`stdout`.
public enum SidecarProcess {
    private static let log = Logger(subsystem: OrbitaXPC.appBundleID, category: "sidecar")

    /// - Parameter environment: montado a cada lançamento (é por onde a chave da sessão chega ao bridge).
    public static func launcher(
        executable: URL,
        arguments: [String],
        environment: @escaping @Sendable () throws -> [String: String] = { [:] },
        workingDirectory: URL? = nil
    ) -> SidecarLauncher {
        {
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            process.currentDirectoryURL = workingDirectory
            // Ambiente mínimo: nada do ambiente do Helper vaza para o sidecar além do necessário.
            var variables = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory()]
            variables.merge(try environment()) { _, new in new }
            process.environment = variables

            let input = Pipe()
            let output = Pipe()
            let errors = Pipe()
            process.standardInput = input
            process.standardOutput = output
            process.standardError = errors

            let (lines, sink) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .unbounded)
            let splitter = LineSplitter()
            output.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                    sink.finish()
                    return
                }
                for line in splitter.feed(chunk) { sink.yield(line) }
            }
            // O `stderr` do sidecar é log sem conteúdo de mensagens (ver CONTRACTS.md, seção 8).
            let errorSplitter = LineSplitter()
            errors.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                    return
                }
                for line in errorSplitter.feed(chunk) {
                    log.info("\(String(decoding: line.prefix(300), as: UTF8.self), privacy: .public)")
                }
            }
            process.terminationHandler = { _ in sink.finish() }

            do {
                try process.run()
            } catch {
                sink.finish()
                throw SidecarError.launchFailed(error.localizedDescription)
            }

            let writer = input.fileHandleForWriting
            let gate = NSLock()
            return SidecarChannel(
                lines: lines,
                send: { line in
                    try gate.withLock {
                        try writer.write(contentsOf: line + Data([0x0A]))
                    }
                },
                close: {
                    gate.withLock { try? writer.close() }
                    // Dá um instante para sair sozinho; se não sair, encerra.
                    DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                        if process.isRunning { process.terminate() }
                    }
                }
            )
        }
    }
}

/// Junta os pedaços lidos do pipe e devolve as linhas completas.
final class LineSplitter: @unchecked Sendable {
    private var buffer = Data()
    private let lock = NSLock()

    func feed(_ chunk: Data) -> [Data] {
        lock.withLock {
            buffer.append(chunk)
            var lines: [Data] = []
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                if !line.isEmpty { lines.append(Data(line)) }
                buffer.removeSubrange(buffer.startIndex...newline)
            }
            return lines
        }
    }
}
