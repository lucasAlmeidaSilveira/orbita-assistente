import Foundation

/// Serviço que o Helper expõe ao app. As mensagens são JSON (`Data`) para manter
/// o protocolo Objective-C mínimo e os tipos Swift livres.
@objc public protocol OrbitaHelperXPC {
    /// `CompanyRequest` → `CompanyResponse`.
    func send(_ request: Data, reply: @escaping @Sendable (Data) -> Void)
    /// Passa a receber pushes (`CompanyUpdate`) pela mesma conexão.
    func subscribe(reply: @escaping @Sendable (Bool) -> Void)
}

/// Interface que o app exporta na mesma conexão para receber avisos do Helper.
@objc public protocol OrbitaAppXPC {
    /// `CompanyUpdate`.
    func push(_ update: Data)
}

public enum OrbitaXPC {
    /// Bundle id do app.
    public static let appBundleID = "dev.orbita.assistente"
    /// Serviço Mach do Helper (LaunchAgent).
    public static let machServiceName = "dev.orbita.assistente.helper"
    /// Plist do LaunchAgent em `Orbita.app/Contents/Library/LaunchAgents/`.
    public static let launchAgentPlistName = "dev.orbita.assistente.helper.plist"
}
