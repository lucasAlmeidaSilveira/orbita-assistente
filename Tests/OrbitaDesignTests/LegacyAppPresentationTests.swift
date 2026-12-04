import Testing
@testable import OrbitaDesign

@Suite("Orbita antigo e item de início: os textos do aviso, da confirmação e da oferta")
struct LegacyAppPresentationTests {
    @Test("A confirmação diz o que vai acontecer, com o caminho que vai para o Lixo")
    func confirmation() {
        #expect(LegacyAppPresentation.confirmTitle == "Encerrar o Orbita antigo e mover para o Lixo?")
        #expect(LegacyAppPresentation.confirmMessage(path: "/Applications/Orbita.app")
            == "O Órbita pede ao antigo que encerre, como o ⌘Q dele, e move /Applications/Orbita.app para o Lixo, de onde dá para tirar. O item de início dele pode continuar em Itens de Início até o macOS perceber.")
        #expect(LegacyAppPresentation.confirm == "Encerrar e mover")
        #expect(LegacyAppPresentation.cancel == "Cancelar")
    }

    @Test("Os motivos começam com ✕; o do Lixo recusado não repete o ponto do macOS")
    func failures() {
        #expect(LegacyAppPresentation.didNotQuit
            == "✕ O Orbita antigo não encerrou em 5 segundos, e nada foi para o Lixo. Encerre pelo menu dele e tente de novo.")
        #expect(LegacyAppPresentation.trashFailed("Você não tem permissão. ")
            == "✕ O Orbita antigo encerrou, mas não foi para o Lixo: Você não tem permissão. Arraste-o de Aplicativos para o Lixo pelo Finder.")
    }

    @Test("A oferta de abrir ao iniciar sessão: o texto de cada estado, e o motivo da recusa antes de tudo")
    func login() {
        #expect(LoginItemPresentation.hint(.off) == "Para o anel aparecer na barra depois de reiniciar o Mac, sem você abrir o app.")
        #expect(LoginItemPresentation.hint(.on) == "O Órbita abre sozinho ao iniciar sessão, só na barra de menus.")
        #expect(LoginItemPresentation.hint(.needsApproval) == "O macOS espera a sua aprovação em Ajustes do Sistema › Geral › Itens de Início.")
        #expect(LoginItemPresentation.hint(.unsupported) == "Só o app instalado abre ao iniciar sessão.")
        #expect(LoginItemPresentation.hint(.on, problem: "recusado") == "recusado")
        #expect(LoginItemPresentation.accessibilityValue(.needsApproval) == "espera aprovação nos Ajustes")
        #expect(LoginItemPresentation.accessibilityValue(.unsupported) == "desligado")
    }
}
