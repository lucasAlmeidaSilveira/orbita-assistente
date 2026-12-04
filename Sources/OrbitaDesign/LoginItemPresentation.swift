import Foundation

/// Abrir o Órbita ao iniciar sessão (fase 7, decisão 8): os textos da linha do painel da barra e da
/// oferta no aviso do Orbita antigo, num lugar só.
public enum LoginItemPresentation {
    public enum State: Equatable, Sendable {
        case off, on
        /// Registrado, mas o macOS espera a sua aprovação em Ajustes do Sistema.
        case needsApproval
        /// Fora do pacote `.app` (o `swift run`) não há item de início.
        case unsupported
    }

    /// A linha do painel da barra.
    public static let title = "Abrir ao iniciar sessão"
    /// A oferta no aviso do Orbita antigo (`docs/design/fontes.png`).
    public static let offerTitle = "Abrir o Órbita ao iniciar sessão"
    public static let approve = "Aprovar nos Ajustes"

    /// O que o item faz ou o que falta, embaixo do título (ou na dica do painel). O motivo do último
    /// pedido recusado vem antes de tudo.
    public static func hint(_ state: State, problem: String? = nil) -> String {
        if let problem { return problem }
        switch state {
        case .on: return "O Órbita abre sozinho ao iniciar sessão, só na barra de menus."
        case .off: return "Para o anel aparecer na barra depois de reiniciar o Mac, sem você abrir o app."
        case .needsApproval: return "O macOS espera a sua aprovação em Ajustes do Sistema › Geral › Itens de Início."
        case .unsupported: return "Só o app instalado abre ao iniciar sessão."
        }
    }

    /// O estado para o VoiceOver.
    public static func accessibilityValue(_ state: State) -> String {
        switch state {
        case .on: "ligado"
        case .needsApproval: "espera aprovação nos Ajustes"
        case .off, .unsupported: "desligado"
        }
    }
}
