import Foundation

/// O aviso do Orbita antigo em Fontes e a confirmação de aposentá-lo (fase 7, decisão 9;
/// `docs/design/fontes.png`).
public enum LegacyAppPresentation {
    public static let state = "◐ Orbita antigo"
    public static let message = "O Orbita antigo continua instalado e com o próprio item na barra de menus. Os limites dele agora aparecem aqui, com as mesmas preferências."
    /// A linha no fim de Fontes, depois de "Agora não", ao lado do rótulo "◐ Orbita antigo".
    public static let line = "Continua instalado, com o próprio item na barra de menus."
    public static let retire = "Encerrar e mover para o Lixo…"
    /// No lugar do botão, enquanto o antigo encerra (até 5 s).
    public static let retiring = "Encerrando o Orbita antigo…"
    public static let notNow = "Agora não"

    public static let confirmTitle = "Encerrar o Orbita antigo e mover para o Lixo?"
    public static func confirmMessage(path: String) -> String {
        "O Órbita pede ao antigo que encerre, como o ⌘Q dele, e move \(path) para o Lixo, de onde dá para tirar. O item de início dele pode continuar em Itens de Início até o macOS perceber."
    }
    public static let confirm = "Encerrar e mover"
    public static let cancel = "Cancelar"

    public static let didNotQuit = "✕ O Orbita antigo não encerrou em 5 segundos, e nada foi para o Lixo. Encerre pelo menu dele e tente de novo."
    /// O antigo encerrou, mas o macOS recusou o Lixo. Fora do desenho, que só mostra o caso de cima.
    public static func trashFailed(_ reason: String) -> String {
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return "✕ O Orbita antigo encerrou, mas não foi para o Lixo: \(reason). Arraste-o de Aplicativos para o Lixo pelo Finder."
    }

    public static let trashedState = "● Orbita antigo no Lixo"
    public static let trashed = "O Orbita antigo foi para o Lixo. Se ele ainda aparecer em Itens de Início, tire por Ajustes do Sistema › Geral."
}
