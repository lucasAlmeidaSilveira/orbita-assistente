import AppKit
import SwiftUI
import OrbitaDesign

/// "Abrir ao iniciar sessão", com o interruptor pequeno do desenho: a linha inteira liga e desliga.
/// Esperando a aprovação do macOS, ela leva aos Ajustes; fora do pacote `.app`, fica apagada.
struct LoginItemRow: View {
    let model: LoginItemModel

    var body: some View {
        let state = model.presentationState
        MenuRow(help: LoginItemPresentation.hint(state, problem: model.problem)) {
            state == .needsApproval ? model.openSystemSettings() : model.toggle()
        } label: {
            Text(LoginItemPresentation.title).font(Tokens.Fonts.body)
            Spacer(minLength: Tokens.Space.s8)
            if state == .needsApproval {
                Text(LoginItemPresentation.approve).font(Tokens.Fonts.mono11).foregroundStyle(Tokens.Colors.attention)
            } else {
                MiniToggle(isOn: model.isOn)
            }
        }
        .disabled(!model.isSupported)
        .opacity(model.isSupported ? 1 : Tokens.Opacity.disabled)
        .accessibilityLabel(LoginItemPresentation.title)
        .accessibilityValue(LoginItemPresentation.accessibilityValue(state))
        .accessibilityAddTraits(.isToggle)
    }
}

/// Uma linha clicável do painel, com realce ao passar o mouse.
struct MenuRow<Label: View>: View {
    let help: String
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Tokens.Space.s8) { label() }
                .padding(.horizontal, Tokens.Space.s14)
                .frame(height: Tokens.Size.menuBarRow)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(isHovered ? Tokens.Colors.surfaceSelected : .clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .orbitaTip(help)
    }
}

/// O item do Órbita na barra de menus, como o AppKit o enxerga.
@MainActor
enum MenuBarItem {
    /// O botão do item, achado pelas janelas do app (o `MenuBarExtra` não o entrega).
    static var button: NSStatusBarButton? {
        func find(in view: NSView?) -> NSStatusBarButton? {
            guard let view else { return nil }
            if let button = view as? NSStatusBarButton { return button }
            return view.subviews.lazy.compactMap { find(in: $0) }.first
        }
        return NSApp.windows.lazy.compactMap { find(in: $0.contentView) }.first
    }

    /// Abre ou fecha o painel, como um clique no item.
    static func toggle() {
        button?.performClick(nil)
    }
}

/// Fecha o painel da barra de menus depois de uma ação que leva à janela.
struct MenuBarDismisser: NSViewRepresentable {
    final class Holder {
        weak var view: NSView?

        /// Fecha pelo próprio item, como um clique. Fechar a janela do painel direto deixaria o
        /// `MenuBarExtra` achando que ele segue aberto, e o clique seguinte no item não abriria nada.
        @MainActor func dismiss() {
            guard view?.window?.isVisible == true else { return }
            MenuBarItem.toggle()
        }
    }

    let holder: Holder

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        holder.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}
