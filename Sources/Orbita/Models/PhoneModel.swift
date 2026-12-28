import Foundation
import Observation
import OrbitaCore

/// O celular do usuário na tela (o cartão dos Ajustes): o estado que o Helper guarda e os pedidos
/// de conectar o bot, parear e desconectar. É do Mac, e não de uma órbita.
@Observable
@MainActor
final class PhoneModel {
    private(set) var state = PhoneState()
    /// `false` até o Helper responder pela primeira vez.
    private(set) var isLoaded = false
    private(set) var isBusy = false
    /// O último pedido que não deu certo, em frase.
    var notice: String?

    @ObservationIgnored private let helper: any HelperClient

    init(helper: any HelperClient) {
        self.helper = helper
    }

    func adopt(_ state: PhoneState) {
        self.state = state
        isLoaded = true
    }

    /// Lê o estado. Só lê: nada sai para o Telegram por abrir a tela. O Helper que não tem o canal
    /// diz isso, e o cartão mostra o motivo.
    func load() async {
        switch try? await helper.send(.phone(.status)) {
        case .phone(let state)?:
            adopt(state)
        case .failure(let message)?:
            notice = message
            isLoaded = true
        default:
            break
        }
    }

    /// `true` quando o Telegram aceitou o token.
    @discardableResult
    func connect(token: String) async -> Bool {
        await send(.connect(token: token))
    }

    func pair() async {
        await send(.pair)
    }

    func disconnect() async {
        await send(.disconnect)
    }

    @discardableResult
    private func send(_ request: PhoneRequest) async -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        defer { isBusy = false }
        notice = nil
        do {
            switch try await helper.send(.phone(request)) {
            case .phone(let state):
                adopt(state)
                return true
            case .failure(let message):
                notice = message
            default:
                notice = HelperClientError.badReply.localizedDescription
            }
        } catch {
            notice = error.localizedDescription
        }
        return false
    }
}
