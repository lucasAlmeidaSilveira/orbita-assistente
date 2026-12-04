import SwiftUI
import OrbitaCore
import OrbitaDesign

/// As paradas de foco do Sistema que o teclado do grafo usa (fase 6, decisão 6).
enum SystemFocus: Hashable {
    /// O grafo das Órbitas: planetas e ligações.
    case graph
    /// O primeiro controle do inspetor (do planeta ou da trajetória).
    case inspector
    /// A barra do Lume. É onde o foco começa ao abrir a tela, como antes de o grafo aceitar foco:
    /// quem abre o app e digita continua falando com o Lume.
    case lume
}

/// O que cada tecla faz com o foco no grafo. Quem devolve `false` deixa a tecla passar.
struct GraphKeyActions {
    /// ← → ↑ ↓
    var move: (GraphDirection) -> Void
    /// Enter
    var open: () -> Void
    /// Espaço
    var toggle: () -> Void
    /// Uma letra sem ⌘, ⌥ nem ⌃ (T, as ligações do planeta).
    var letter: (Character) -> Bool = { _ in false }
    /// ⌫
    var delete: () -> Bool = { false }
    /// Esc
    var escape: () -> Bool = { false }
}

/// Faz de uma camada do grafo uma parada de foco com as teclas dele. Não depende de "Navegação
/// por teclado" nos Ajustes do macOS: a camada aceita o foco como um campo de texto.
///
/// A camada não pode conter a barra do Lume: as teclas de quem está dentro sobem até aqui, e
/// digitar "t" ou espaço na barra viraria comando do grafo.
private struct GraphKeyboard: ViewModifier {
    let focus: FocusState<SystemFocus?>.Binding
    let actions: GraphKeyActions

    func body(content: Content) -> some View {
        content
            .focusable(interactions: .edit)
            .focused(focus, equals: .graph)
            .focusEffectDisabled()
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                guard Self.isPlain(press) else { return .ignored }
                switch press.key {
                case .leftArrow: actions.move(.left)
                case .rightArrow: actions.move(.right)
                case .upArrow: actions.move(.up)
                default: actions.move(.down)
                }
                return .handled
            }
            .onKeyPress(.return) {
                actions.open()
                return .handled
            }
            .onKeyPress(.space) {
                actions.toggle()
                return .handled
            }
            // No macOS a tecla ⌫ não chega como tecla: vira o comando Apagar do sistema.
            .onDeleteCommand { _ = actions.delete() }
            .onKeyPress(.escape) { actions.escape() ? .handled : .ignored }
            .onKeyPress(characters: .letters) { press in
                guard Self.isPlain(press), let letter = press.characters.lowercased().first else { return .ignored }
                return actions.letter(letter) ? .handled : .ignored
            }
    }

    /// Sem ⌘, ⌥ nem ⌃: os atalhos do app (⌘K, ⌘+) passam direto.
    private static func isPlain(_ press: KeyPress) -> Bool {
        press.modifiers.isDisjoint(with: [.command, .option, .control])
    }
}

extension View {
    func graphKeyboard(_ focus: FocusState<SystemFocus?>.Binding, _ actions: GraphKeyActions) -> some View {
        modifier(GraphKeyboard(focus: focus, actions: actions))
    }
}

/// A linha que aparece enquanto o grafo tem o foco do teclado: diz que ele está com o foco e
/// quais teclas valem. É o indicador de foco do grafo, em texto.
struct KeyboardHint: View {
    let keys: String

    var body: some View {
        HUDLabel("Teclado · \(keys)", color: Tokens.Colors.accent, tracking: Tokens.Tracking.planet)
            .padding(.horizontal, Tokens.Space.s10)
            .frame(height: Tokens.Size.keyboardHint)
            .background(Tokens.Colors.bgChrome.opacity(Tokens.Opacity.toast), in: RoundedRectangle(cornerRadius: Tokens.Radius.small))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.small).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
            .accessibilityLabel("Grafo com o foco do teclado. \(keys)")
            .allowsHitTesting(false)
    }

    static let orbits = "← → na órbita · ↑ ↓ entre órbitas · ↵ inspetor · espaço pausa · T ligações"
    /// Com uma ligação selecionada: o que muda é o que ⌫, espaço e esc fazem com ela.
    static let trajectory = "T próxima ligação · ↵ inspetor · espaço pausa · ⌫ remover · esc volta ao planeta"
}

/// Dá às prévias (e a quem monta a tela fora do `SystemScreen`) um foco de verdade.
struct SystemFocusHost<Content: View>: View {
    @FocusState private var focus: SystemFocus?
    @ViewBuilder let content: (FocusState<SystemFocus?>.Binding) -> Content

    var body: some View { content($focus) }
}

struct KeyboardHint_Previews: PreviewProvider {
    static var previews: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s12) {
            KeyboardHint(keys: KeyboardHint.orbits)
            KeyboardHint(keys: KeyboardHint.trajectory)
        }
        .padding(Tokens.Space.s24)
        .background(Tokens.Colors.bg)
        .previewDisplayName("Teclado no grafo · planeta e ligação")
    }
}
