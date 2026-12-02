import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Telas da navegação lateral.
enum Route: String, CaseIterable, Identifiable {
    case sistema, tarefas, aguardando, fontes, modelos

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sistema: "Sistema"
        case .tarefas: "Tarefas"
        case .aguardando: "Aguardando você"
        case .fontes: "Fontes"
        case .modelos: "Modelos"
        }
    }

    var symbol: String {
        switch self {
        case .sistema: "circle"
        case .tarefas: "checkmark.square"
        case .aguardando: "sun.max"
        case .fontes: "star"
        case .modelos: "cpu"
        }
    }

    /// Telas que já existem nesta fase. As outras aparecem na navegação, desabilitadas.
    var isAvailable: Bool {
        self == .sistema || self == .modelos
    }
}

/// A janela inteira: cabeçalho de 52 pt, navegação à esquerda e a tela escolhida.
struct AppShell: View {
    let model: SystemModel
    let providers: ProvidersModel
    @State private var route: Route

    init(model: SystemModel, providers: ProvidersModel, route: Route = .sistema) {
        self.model = model
        self.providers = providers
        self._route = State(initialValue: route)
    }

    var body: some View {
        VStack(spacing: 0) {
            HeaderBar(statusLine: model.statusLine, isOnline: model.connection == .connected)
            HStack(spacing: 0) {
                Sidebar(route: $route, pendingCount: model.snapshot.pendingApprovals.count, isOnline: model.connection == .connected)
                Group {
                    switch route {
                    case .modelos:
                        ModelsScreen(model: providers)
                    default:
                        SystemScreen(model: model)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: Tokens.Size.windowMin.width, minHeight: Tokens.Size.windowMin.height)
        .background(Tokens.Colors.bg)
        .background(WindowChrome())
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .foregroundStyle(Tokens.Colors.textPrimary)
    }
}

/// Linha fina de separação, na cor de borda sutil.
struct Hairline: View {
    enum Axis { case horizontal, vertical }
    let axis: Axis

    var body: some View {
        Rectangle()
            .fill(Tokens.Colors.borderSubtle)
            .frame(width: axis == .vertical ? Tokens.Stroke.hairline : nil, height: axis == .horizontal ? Tokens.Stroke.hairline : nil)
            .accessibilityHidden(true)
    }
}

struct HeaderBar: View {
    let statusLine: String
    let isOnline: Bool

    var body: some View {
        HStack(spacing: Tokens.Space.s16) {
            HStack(spacing: Tokens.Space.s10) {
                OrbitaGlyph()
                Text("Órbita")
                    .font(Tokens.Fonts.brand)
                    .tracking(Tokens.Tracking.brand)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            Text(statusLine)
                .font(Tokens.Fonts.mono11)
                .tracking(Tokens.Tracking.status)
                .foregroundStyle(isOnline ? Tokens.Colors.textMuted : Tokens.Colors.attention)
                .lineLimit(1)

            Spacer(minLength: Tokens.Space.s16)

            // Busca e lançamento de agentes chegam com o Lume (fase 4): os controles já ocupam o lugar.
            Button {} label: {
                HStack(spacing: Tokens.Space.s8) {
                    Image(systemName: "magnifyingglass").font(Tokens.Fonts.iconSearch)
                    Text("Buscar ou comandar").font(Tokens.Fonts.body)
                    Spacer()
                    Text("⌘K").font(Tokens.Fonts.mono11)
                }
                .foregroundStyle(Tokens.Colors.textMuted)
                .padding(.horizontal, Tokens.Space.s12)
                .frame(width: Tokens.Size.searchField, height: Tokens.Size.buttonBar)
                .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
                .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
            }
            .buttonStyle(.plain)
            .disabled(true)
            .help("A busca chega numa próxima fase")

            Button {} label: {
                Label("Lançar agente", systemImage: "plus").labelStyle(.titleAndIcon)
            }
            .buttonStyle(.orbita(.primary, height: Tokens.Size.buttonBar))
            .disabled(true)
            .help("Criar agentes chega com o Lume, numa próxima fase")
        }
        .padding(.leading, Tokens.Size.brandLeading)
        .padding(.trailing, Tokens.Space.s16)
        .frame(height: Tokens.Size.header)
        .background(Tokens.Colors.bgChrome)
        .overlay(alignment: .bottom) { Hairline(axis: .horizontal) }
    }
}

struct Sidebar: View {
    @Binding var route: Route
    let pendingCount: Int
    let isOnline: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s4) {
            ForEach(Route.allCases) { item in
                NavItem(item: item, isSelected: route == item, badge: item == .aguardando ? pendingCount : 0) {
                    route = item
                }
            }

            VStack(alignment: .leading, spacing: Tokens.Space.s8) {
                HUDLabel("Órbitas")
                ForEach(Orbit.allCases, id: \.self) { orbit in
                    HStack(spacing: Tokens.Space.s8) {
                        Circle().fill(orbit.color).frame(width: Tokens.Size.dot, height: Tokens.Size.dot)
                        Text(orbit.displayName).font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textSecondary)
                    }
                }
            }
            .padding(.horizontal, Tokens.Space.s12)
            .padding(.top, Tokens.Space.s20)
            .accessibilityElement(children: .combine)

            Spacer(minLength: 0)

            HStack(spacing: Tokens.Space.s10) {
                LumeStar(size: Tokens.Size.lumeAvatar)
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    Text("Lume").font(Tokens.Fonts.captionSemibold)
                    Text(isOnline ? "ORQUESTRADOR · PRONTO" : "ORQUESTRADOR · FORA DO AR")
                        .font(Tokens.Fonts.hudLabel)
                        .foregroundStyle(Tokens.Colors.textMuted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Tokens.Space.s12)
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.card).strokeBorder(Tokens.Colors.borderSubtle, lineWidth: Tokens.Stroke.hairline))
            .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, Tokens.Size.sidebarPadding)
        .padding(.vertical, Tokens.Space.s16)
        .frame(width: Tokens.Size.sidebar)
        .background(Tokens.Colors.bgSidebar)
        .overlay(alignment: .trailing) { Hairline(axis: .vertical) }
    }
}

private struct NavItem: View {
    let item: Route
    let isSelected: Bool
    let badge: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Tokens.Space.s10) {
                Group {
                    if item == .sistema {
                        OrbitaGlyph(size: Tokens.Size.navIcon, star: Tokens.Colors.accent)
                    } else {
                        Image(systemName: item.symbol).font(Tokens.Fonts.iconNav)
                    }
                }
                .frame(width: Tokens.Size.navIcon, height: Tokens.Size.navIcon)
                Text(item.title).font(isSelected ? Tokens.Fonts.bodyMedium : Tokens.Fonts.body)
                Spacer(minLength: 0)
                if badge > 0 {
                    Text("\(badge)")
                        .font(Tokens.Fonts.badge)
                        .foregroundStyle(Tokens.Colors.onAttention)
                        .padding(.horizontal, Tokens.Space.s6)
                        .frame(minWidth: Tokens.Size.badge.width, minHeight: Tokens.Size.badge.height)
                        .background(Tokens.Colors.attention, in: Capsule())
                }
            }
            .foregroundStyle(isSelected ? Tokens.Colors.textPrimary : Tokens.Colors.textTertiary)
            .padding(.horizontal, Tokens.Space.s12)
            .frame(height: Tokens.Size.navItem)
            .background(isSelected ? Tokens.Colors.surfaceSelected : .clear, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
            .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.control))
        }
        .buttonStyle(.plain)
        .disabled(!item.isAvailable)
        .opacity(item.isAvailable ? 1 : Tokens.Opacity.disabled)
        .help(item.isAvailable ? item.title : "\(item.title) chega numa próxima fase")
        .accessibilityLabel(badge > 0 ? "\(item.title), \(badge) pendentes" : item.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

#if DEBUG
struct AppShell_Previews: PreviewProvider {
    static var previews: some View {
        let client = DemoRuntimeClient()
        let model = SystemModel(client: client)
        AppShell(model: model, providers: ProvidersModel(client: client))
            .task { model.start() }
            .frame(width: Tokens.Size.windowDefault.width, height: Tokens.Size.windowDefault.height)
            .previewDisplayName("Janela · sistema de demonstração")
        VStack(spacing: 0) {
            HeaderBar(statusLine: "LUME ONLINE · 3 EM ÓRBITA · 1 EM ECLIPSE", isOnline: true)
            HeaderBar(statusLine: "HELPER INDISPONÍVEL", isOnline: false)
        }
        .frame(width: Tokens.Size.windowMin.width)
        .previewDisplayName("Cabeçalho · conectado e fora do ar")
    }
}
#endif
