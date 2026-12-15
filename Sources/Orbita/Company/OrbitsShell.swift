import SwiftUI
import OrbitaCore
import OrbitaDesign

/// A janela: a casca da empresa da órbita aberta e, por cima dela, a folha de criar ou editar uma
/// órbita e a confirmação de apagar. Trocar de órbita troca a casca inteira.
struct OrbitsShell: View {
    @Bindable var orbits: OrbitsModel
    let plan: PlanUsageModel
    let router: AppRouter
    let options: LaunchOptions
    /// As opções de abertura valem para a órbita em que a janela abriu, uma vez.
    @State private var opening: OrbitID?

    init(orbits: OrbitsModel, plan: PlanUsageModel, router: AppRouter, options: LaunchOptions) {
        self.orbits = orbits
        self.plan = plan
        self.router = router
        self.options = options
        _opening = State(initialValue: orbits.currentID)
    }

    var body: some View {
        let current = orbits.current
        let isOpening = opening == current.id
        CompanyShell(
            model: current.company, orbits: orbits, plan: plan, router: router, memory: current.memory,
            conversation: isOpening ? options.conversation : nil, review: isOpening ? options.review : nil,
            script: isOpening ? options.lume : [], showsPalette: isOpening && options.showsPalette
        )
        .id(current.id)
        .background { OrbitShortcuts(orbits: orbits) }
        .onChange(of: orbits.currentID) { opening = nil }
        .sheet(item: $orbits.editor) { editor in OrbitEditorSheet(orbits: orbits, editor: editor) }
        .modifier(OrbitDeletion(orbits: orbits))
    }
}

/// A confirmação de apagar, com o que se perde.
private struct OrbitDeletion: ViewModifier {
    @Bindable var orbits: OrbitsModel

    func body(content: Content) -> some View {
        let name = orbits.deleting.flatMap { orbits.orbit($0)?.name } ?? ""
        content.alert(
            "Apagar a órbita \(name)?",
            isPresented: Binding(get: { orbits.deleting != nil }, set: { if !$0 { orbits.deleting = nil } }),
            presenting: orbits.deleting
        ) { id in
            Button("Apagar órbita", role: .destructive) { Task { await orbits.delete(id) } }
            Button("Manter", role: .cancel) {}
        } message: { id in
            Text(OrbitPresentation.deletionWarning(orbits.facts(of: id)))
        }
    }
}

/// ⌘1 a ⌘9 na janela. O menu Órbitas mostra os mesmos, mas o SwiftUI só refaz um menu quando ele
/// abre: sozinho, o atalho de uma órbita nova não responderia até alguém abri-lo.
private struct OrbitShortcuts: View {
    let orbits: OrbitsModel

    var body: some View {
        ForEach(Array(orbits.orbits.prefix(9).enumerated()), id: \.element.id) { index, orbit in
            Button("Trocar para \(orbit.name)") { orbits.select(orbit.id) }
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                .buttonStyle(.plain)
                .focusable(false)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }
}

/// O menu Órbitas, na barra do macOS: trocar e criar.
struct OrbitCommands: Commands {
    let orbits: OrbitsModel
    let router: AppRouter

    var body: some Commands {
        CommandMenu("Órbitas") { OrbitMenuItems(orbits: orbits, router: router) }
    }
}

/// Os itens do menu. Numa `View` própria: um `Commands` não acompanha as mudanças de um `@Observable`,
/// e o menu ficaria com a lista de quando o app abriu.
private struct OrbitMenuItems: View {
    let orbits: OrbitsModel
    let router: AppRouter

    var body: some View {
        ForEach(Array(orbits.orbits.enumerated()), id: \.element.id) { index, orbit in
            let item = Button(orbit.name) {
                orbits.select(orbit.id)
                router.open()
            }
            .disabled(orbits.editor != nil)
            if index < 9 {
                item.keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
            } else {
                item
            }
        }
        Divider()
        Button("Nova órbita…") {
            router.open()
            orbits.editor = .create
        }
        .disabled(orbits.editor != nil || !orbits.canCreate)
        Button("Gerenciar órbitas") { router.open(.company(.orbits)) }
    }
}

/// O seletor no alto da barra lateral: em que órbita a janela está, e o menu das outras.
struct OrbitSwitcher: View {
    let orbits: OrbitsModel
    /// Abre a tela de todas.
    let manage: @MainActor () -> Void
    @State private var isHovered = false

    var body: some View {
        let current = orbits.currentOrbit
        let facts = orbits.facts(of: orbits.currentID)
        let elsewhere = OrbitPresentation.elsewhere(orbits.askingElsewhere)
        OrbitaMenu {
            OrbitaMenuEntry.header("Órbitas")
            for (index, orbit) in orbits.orbits.enumerated() { entry(orbit, at: index) }
            OrbitaMenuEntry.divider
            OrbitaMenuEntry.item("Nova órbita…", isEnabled: orbits.canCreate) { orbits.editor = .create }
            OrbitaMenuEntry.item("Gerenciar órbitas") { manage() }
        } label: { isOpen in
            HStack(spacing: Tokens.Space.s10) {
                OrbitEmblem(color: current?.color ?? .cyan, symbol: current?.symbol ?? .star)
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    Text(current?.name ?? Orbit.originName)
                        .font(Tokens.Fonts.bodySemibold)
                        .foregroundStyle(Tokens.Colors.textPrimary)
                        .lineLimit(1)
                    // O que pede você fora daqui interessa mais do que a contagem desta equipe.
                    Text(elsewhere.map { "◐ \($0)" } ?? OrbitPresentation.team(facts))
                        .font(Tokens.Fonts.small)
                        .foregroundStyle(elsewhere != nil ? Tokens.Colors.attention : Tokens.Colors.textMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(Tokens.Fonts.iconArrow)
                    .foregroundStyle(Tokens.Colors.textMuted)
            }
            .padding(.horizontal, Tokens.Space.s10)
            .frame(height: Tokens.Size.orbitSwitcher)
            .background(
                isOpen || isHovered ? Tokens.Colors.surfaceSelected : Tokens.Colors.surfaceRaised,
                in: RoundedRectangle(cornerRadius: Tokens.Radius.control)
            )
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(
                isOpen ? Tokens.Colors.borderStrong : Tokens.Colors.cardBorder, lineWidth: Tokens.Stroke.hairline
            ))
            .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.control))
        }
        .onHover { isHovered = $0 }
        .accessibilityLabel("Trocar de órbita")
        .accessibilityValue(
            OrbitPresentation.spoken(current?.name ?? Orbit.originName, facts, isCurrent: true)
                + (elsewhere.map { ", \($0)" } ?? "")
        )
    }

    private func entry(_ orbit: Orbit, at index: Int) -> OrbitaMenuEntry {
        let line = OrbitPresentation.line(orbits.facts(of: orbit.id))
        return .item(
            orbit.name, detail: line.text, trailing: index < 9 ? "⌘\(index + 1)" : nil, isChecked: orbit.id == orbits.currentID,
            emblem: OrbitEmblem(color: orbit.color, symbol: orbit.symbol, size: Tokens.Size.orbitEmblemSmall)
        ) { orbits.select(orbit.id) }
    }
}
