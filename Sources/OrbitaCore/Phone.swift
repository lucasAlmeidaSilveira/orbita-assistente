import Foundation

/// O celular do usuário, por um bot privado do Telegram (`docs/ARCHITECTURE.md`): é por ele que as
/// propostas e as demandas que pedem o usuário chegam fora do Mac, e por onde ele responde. É do
/// Mac, e não de uma órbita: um bot só, e cada mensagem diz de qual órbita é.
public struct PhoneState: Codable, Sendable, Hashable {
    public enum Stage: Codable, Sendable, Hashable {
        /// Sem bot: nada sai do Mac.
        case off
        /// Com o token do bot, sem celular pareado.
        case unpaired
        /// Esperando o usuário mandar o código ao bot, até `until`.
        case pairing(code: String, until: Date)
        /// Pareado: as pendências saem para o celular.
        case on
    }

    public var stage: Stage
    /// O nome do bot, como o Telegram o mostra (`@orbita_bot`); `nil` sem bot.
    public var bot: String?
    /// Por que o canal não está funcionando agora, em frase; `nil` quando está.
    public var problem: String?

    public init(stage: Stage = .off, bot: String? = nil, problem: String? = nil) {
        self.stage = stage
        self.bot = bot
        self.problem = problem
    }
}

/// App → Helper: o que os Ajustes pedem sobre o celular. Todos devolvem `HelperResponse.phone`.
public enum PhoneRequest: Codable, Sendable, Hashable {
    case status
    /// Confere o token com o Telegram e o guarda no Keychain. Não pareia.
    case connect(token: String)
    /// Gera um código novo, que o usuário manda ao bot. O celular pareado antes continua valendo
    /// até o código novo chegar.
    case pair
    /// Tira o token do Keychain e esquece o celular.
    case disconnect
}

public enum PhoneLimits {
    /// Por quanto tempo um código de pareamento vale.
    public static let pairingWindow: TimeInterval = 600
    /// Na conversa com o Lume, quantas falas seguem para o celular depois de uma mensagem do usuário,
    /// e por quanto tempo: ele responde, vai à equipe e volta, então a conversa não acaba na primeira fala.
    public static let lumeMessages = 8
    public static let lumeWindow: TimeInterval = 1_800
    /// Quantos códigos errados encerram o pareamento.
    public static let pairingAttempts = 5
    /// O maior texto que o Telegram aceita numa mensagem é 4.096; o do Órbita para antes.
    public static let maxMessage = 3_800
    /// Quanto do detalhe de uma proposta e de uma fala de agente vai ao celular.
    public static let maxDetail = 1_500
    /// Quantas falas de agente seguem para o celular depois de uma resposta do usuário por lá.
    public static let followedMessages = 5
    /// Por quanto tempo o Órbita espera essas falas.
    public static let followWindow: TimeInterval = 3_600
    /// Quantas mensagens mandadas o Órbita lembra, para ligar a resposta ao que ela responde.
    public static let rememberedMessages = 300
    /// O prazo de uma chamada comum ao Telegram, em segundos.
    public static let timeout: TimeInterval = 20
    /// Por quantos segundos o Telegram segura a pergunta por novidades.
    public static let pollSeconds = 50
}
