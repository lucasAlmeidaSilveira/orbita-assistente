import Foundation

/// Abre um script `.command` no Terminal. Atrás de um protocolo para os testes não abrirem nada.
public protocol TerminalLauncher: Sendable {
    func open(script: URL) throws
}

/// O Terminal do macOS, pelo `open`: funciona a partir do Helper, que não tem interface.
public struct SystemTerminal: TerminalLauncher {
    public init() {}

    public func open(script: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", "Terminal", script.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw TerminalError.failed(process.terminationStatus)
        }
    }
}

public enum TerminalError: Error, LocalizedError, Hashable {
    case failed(Int32)

    public var errorDescription: String? {
        switch self {
        case .failed(let status): "O Terminal não abriu (saída \(status))."
        }
    }
}
