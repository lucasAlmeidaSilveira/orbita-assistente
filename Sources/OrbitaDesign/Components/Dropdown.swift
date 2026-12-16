import AppKit
import Observation
import SwiftUI

// MARK: Opções

/// Uma linha do menu suspenso do Órbita: um título de seção, um aviso, uma divisória ou uma opção.
public struct OrbitaMenuEntry {
    public enum Tone: Sendable, Equatable { case normal, attention, danger }

    public struct Item {
        public let title: String
        /// Uma segunda linha, menor: "rápido e barato, para quem roda a cada mensagem".
        public let detail: String?
        /// À direita, em mono: o preço, a data.
        public let trailing: String?
        /// `nil`: a opção não é de escolha (uma ação). `true`: a escolhida, com a marca.
        public let isChecked: Bool?
        public let isEnabled: Bool
        public let tone: Tone
        /// Escolher não fecha o menu (escolha de várias pessoas, por exemplo).
        public let keepsOpen: Bool
        /// O emblema de uma órbita, antes do título.
        public let emblem: OrbitEmblem?
        let action: @MainActor () -> Void
    }

    enum Kind {
        case header(String)
        case note(String, Tone)
        case divider
        case item(Item)
    }

    let kind: Kind

    /// Título de seção, em `hudLabel`: "MODELO", "ESFORÇO".
    public static func header(_ title: String) -> Self { Self(kind: .header(title)) }

    /// Um aviso que não se escolhe: "◐ Falta a chave da Anthropic".
    public static func note(_ text: String, tone: Tone = .normal) -> Self { Self(kind: .note(text, tone)) }

    public static var divider: Self { Self(kind: .divider) }

    public static func item(
        _ title: String, detail: String? = nil, trailing: String? = nil, isChecked: Bool? = nil,
        isEnabled: Bool = true, tone: Tone = .normal, keepsOpen: Bool = false, emblem: OrbitEmblem? = nil,
        action: @escaping @MainActor () -> Void
    ) -> Self {
        Self(kind: .item(Item(
            title: title, detail: detail, trailing: trailing, isChecked: isChecked,
            isEnabled: isEnabled, tone: tone, keepsOpen: keepsOpen, emblem: emblem, action: action
        )))
    }

    /// A opção, se a linha for uma.
    public var item: Item? {
        if case .item(let item) = kind { return item }
        return nil
    }

    var isSelectable: Bool { item?.isEnabled == true }
}

extension OrbitaMenuEntry.Item {
    /// O que o VoiceOver diz da opção: "Claude Haiku, rápido e barato…, US$ 0,10 / 0,50, escolhido".
    public var spoken: String {
        ([title] + spokenValue).joined(separator: ", ")
    }

    /// O que vem depois do título: o detalhe, o que fica à direita e o estado.
    var spokenValue: [String] {
        var parts: [String] = []
        if let detail { parts.append(detail) }
        if let trailing { parts.append(trailing) }
        if isChecked == true { parts.append("escolhido") }
        if !isEnabled { parts.append("indisponível") }
        return parts
    }
}

extension Array where Element == OrbitaMenuEntry {
    /// A linha que abre destacada: a opção escolhida, se houver.
    var initialHighlight: Int? {
        firstIndex { $0.isSelectable && $0.item?.isChecked == true }
    }

    /// A próxima opção que se escolhe, de `current` para baixo (`delta` 1) ou para cima (-1),
    /// dando a volta como os menus do macOS. Sem destaque, ↓ vai à primeira e ↑ à última.
    func step(from current: Int?, by delta: Int) -> Int? {
        let selectable = indices.filter { self[$0].isSelectable }
        guard !selectable.isEmpty else { return nil }
        guard let current, let position = selectable.firstIndex(of: current) else {
            return delta > 0 ? selectable.first : selectable.last
        }
        return selectable[(position + delta % selectable.count + selectable.count) % selectable.count]
    }

    /// Alguma opção é de escolha: a coluna da marca aparece em todas, para os títulos alinharem.
    var showsChecks: Bool {
        contains { $0.item?.isChecked != nil }
    }
}

/// Monta as linhas do menu com `if`, `for` e as chamadas `.item`, `.header`, `.note` e `.divider`.
@resultBuilder
public enum OrbitaMenuBuilder {
    public static func buildExpression(_ entry: OrbitaMenuEntry) -> [OrbitaMenuEntry] { [entry] }
    public static func buildExpression(_ entries: [OrbitaMenuEntry]) -> [OrbitaMenuEntry] { entries }
    public static func buildBlock(_ parts: [OrbitaMenuEntry]...) -> [OrbitaMenuEntry] { parts.flatMap { $0 } }
    public static func buildOptional(_ part: [OrbitaMenuEntry]?) -> [OrbitaMenuEntry] { part ?? [] }
    public static func buildEither(first: [OrbitaMenuEntry]) -> [OrbitaMenuEntry] { first }
    public static func buildEither(second: [OrbitaMenuEntry]) -> [OrbitaMenuEntry] { second }
    public static func buildArray(_ parts: [[OrbitaMenuEntry]]) -> [OrbitaMenuEntry] { parts.flatMap { $0 } }
}

// MARK: Gatilho

/// O menu suspenso do Órbita, no lugar do `Menu` do sistema: abre embaixo do gatilho numa lista
/// com a cara do app (o balão do arraste de ligar, opaco: fundo `correctionBg`, borda `correctionBorder`), a opção
/// escolhida marcada em ciano e o destaque em `segmentActive`. ↑ ↓ escolhem, Enter confirma,
/// Esc ou um clique fora fecham. O rótulo recebe `isOpen` para mostrar o gatilho aceso.
public struct OrbitaMenu<Label: View>: View {
    private let entries: () -> [OrbitaMenuEntry]
    private let label: (Bool) -> Label
    @State private var isOpen = false
    @State private var handle = MenuHandle()

    public init(@OrbitaMenuBuilder entries: @escaping () -> [OrbitaMenuEntry], @ViewBuilder label: @escaping (_ isOpen: Bool) -> Label) {
        self.entries = entries
        self.label = label
    }

    public var body: some View {
        Button(action: toggle) {
            label(isOpen)
        }
        .buttonStyle(.plain)
        .background(MenuAnchor(handle: handle, entries: entries).accessibilityHidden(true))
    }

    private func toggle() {
        guard let view = handle.view else { return }
        let presenter = OrbitaMenuPresenter.shared
        if presenter.isOpen(from: view) {
            presenter.close()
            return
        }
        isOpen = true
        let isOpen = $isOpen
        presenter.open(from: view, entries: entries) { isOpen.wrappedValue = false }
    }
}

/// Guarda a view do AppKit atrás do gatilho: é dela que sai o quadro de onde o menu abre.
final class MenuHandle {
    weak var view: MenuAnchorView?
}

private struct MenuAnchor: NSViewRepresentable {
    let handle: MenuHandle
    let entries: () -> [OrbitaMenuEntry]

    func makeNSView(context: Context) -> MenuAnchorView {
        let view = MenuAnchorView()
        handle.view = view
        return view
    }

    func updateNSView(_ view: MenuAnchorView, context: Context) {
        handle.view = view
        // A tela mudou com o menu aberto: as opções acompanham (a marca, um aviso novo).
        OrbitaMenuPresenter.shared.refresh(from: view, entries: entries)
    }

    static func dismantleNSView(_ view: MenuAnchorView, coordinator: ()) {
        if OrbitaMenuPresenter.shared.isOpen(from: view) { OrbitaMenuPresenter.shared.close() }
    }
}

final class MenuAnchorView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil, OrbitaMenuPresenter.shared.isOpen(from: self) { OrbitaMenuPresenter.shared.close() }
    }
}

// MARK: Lista

/// O estado do menu aberto, que a lista desenha.
@MainActor @Observable
final class MenuState {
    var entries: [OrbitaMenuEntry] = []
    var highlighted: Int?
    /// O quadro de cada linha, em pontos da lista (origem em cima): o mouse acha a linha por ele.
    var rowFrames: [Int: CGRect] = [:]

    func row(at point: CGPoint) -> Int? {
        rowFrames.first { entries.indices.contains($0.key) && entries[$0.key].isSelectable && $0.value.contains(point) }?.key
    }
}

/// Como a lista se mede e se desenha: primeiro sem largura (para achar a largura que ela quer),
/// depois com a largura certa e, quando não cabe, com a altura que cabe e rolando.
enum MenuLayout: Equatable {
    case measuring
    case fixed(width: CGFloat, scrollHeight: CGFloat?)
}

struct MenuPanelContent: View {
    let state: MenuState
    let layout: MenuLayout
    let choose: (Int) -> Void

    static let space = "orbitaMenu"

    var body: some View {
        Group {
            switch layout {
            case .measuring:
                rows.fixedSize()
            case .fixed(let width, nil):
                rows.frame(width: width)
            case .fixed(let width, let height?):
                ScrollView(.vertical) { rows.frame(width: width) }
                    .scrollIndicators(.automatic)
                    .frame(width: width, height: height)
            }
        }
        // O tom do balão do arraste de ligar, opaco: o que está embaixo não vaza nas letras.
        .background(Tokens.Colors.correctionBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
        .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.control))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.correctionBorder, lineWidth: Tokens.Stroke.hairline))
        .coordinateSpace(.named(Self.space))
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Menu")
    }

    private var rows: some View {
        OrbitaMenuList(
            entries: state.entries, highlighted: state.highlighted, choose: choose,
            onFrame: layout == .measuring ? nil : { index, frame in
                if state.rowFrames[index] != frame { state.rowFrames[index] = frame }
            }
        )
    }
}

/// As linhas do menu. Fica pública para as prévias das telas mostrarem o menu aberto.
public struct OrbitaMenuList: View {
    private let entries: [OrbitaMenuEntry]
    private let highlighted: Int?
    private let choose: (Int) -> Void
    private let onFrame: ((Int, CGRect) -> Void)?

    public init(entries: [OrbitaMenuEntry], highlighted: Int? = nil) {
        self.init(entries: entries, highlighted: highlighted, choose: { _ in }, onFrame: nil)
    }

    init(entries: [OrbitaMenuEntry], highlighted: Int?, choose: @escaping (Int) -> Void, onFrame: ((Int, CGRect) -> Void)?) {
        self.entries = entries
        self.highlighted = highlighted
        self.choose = choose
        self.onFrame = onFrame
    }

    public var body: some View {
        let showsChecks = entries.showsChecks
        VStack(alignment: .leading, spacing: 0) {
            ForEach(entries.indices, id: \.self) { index in
                switch entries[index].kind {
                case .header(let title):
                    HUDLabel(title, tracking: Tokens.Tracking.legend)
                        .padding(.horizontal, Tokens.Space.s10)
                        .padding(.top, index == 0 ? Tokens.Space.s6 : Tokens.Space.s10)
                        .padding(.bottom, Tokens.Space.s4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                case .note(let text, let tone):
                    Text(text)
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Self.color(tone, fallback: Tokens.Colors.textTertiary))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, Tokens.Space.s10)
                        .padding(.vertical, Tokens.Space.s6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .divider:
                    Rectangle()
                        .fill(Tokens.Colors.rowDivider)
                        .frame(height: Tokens.Stroke.hairline)
                        .padding(.vertical, Tokens.Space.s4)
                        .padding(.horizontal, Tokens.Space.s6)
                        .accessibilityHidden(true)
                case .item(let item):
                    row(item, index: index, showsChecks: showsChecks)
                }
            }
        }
        .padding(Tokens.Space.s4)
    }

    private func row(_ item: OrbitaMenuEntry.Item, index: Int, showsChecks: Bool) -> some View {
        let isHighlighted = highlighted == index && item.isEnabled
        let titleColor = item.isEnabled ? Self.color(item.tone, fallback: Tokens.Colors.textPrimary) : Tokens.Colors.textMuted
        return Button {
            choose(index)
        } label: {
            // A marca fica na altura da primeira linha; o que vai à direita, na linha do título, e
            // o detalhe embaixo, com a largura toda.
            HStack(alignment: .top, spacing: Tokens.Space.s8) {
                if showsChecks {
                    Image(systemName: "checkmark")
                        .font(Tokens.Fonts.iconClose)
                        .foregroundStyle(Tokens.Colors.accent)
                        .opacity(item.isChecked == true ? 1 : 0)
                        .frame(width: Tokens.Size.menuCheck, height: Tokens.Size.planetNameLine)
                }
                if let emblem = item.emblem { emblem.padding(.vertical, Tokens.Space.s2) }
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s12) {
                        Text(item.title)
                            .font(item.isChecked == true ? Tokens.Fonts.bodyMedium : Tokens.Fonts.body)
                            .foregroundStyle(titleColor)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if let trailing = item.trailing {
                            Text(trailing)
                                .font(Tokens.Fonts.mono11)
                                .foregroundStyle(isHighlighted ? Tokens.Colors.textSecondary : Tokens.Colors.textMuted)
                                .fixedSize()
                        }
                    }
                    if let detail = item.detail {
                        Text(detail)
                            .font(Tokens.Fonts.small)
                            .foregroundStyle(Tokens.Colors.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, Tokens.Space.s10)
            .padding(.vertical, Tokens.Space.s6)
            .frame(minHeight: Tokens.Size.menuRow)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isHighlighted ? Tokens.Colors.segmentActive : .clear, in: RoundedRectangle(cornerRadius: Tokens.Radius.small))
            .contentShape(Rectangle())
            .background {
                if let onFrame {
                    GeometryReader { proxy in
                        Color.clear.onChange(of: proxy.frame(in: .named(MenuPanelContent.space)), initial: true) { _, frame in
                            onFrame(index, frame)
                        }
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(!item.isEnabled)
        .accessibilityLabel(item.title)
        .accessibilityValue(item.spokenValue.joined(separator: ", "))
        .accessibilityAddTraits(item.isChecked == true ? .isSelected : [])
    }

    private static func color(_ tone: OrbitaMenuEntry.Tone, fallback: Color) -> Color {
        switch tone {
        case .normal: fallback
        case .attention: Tokens.Colors.attention
        case .danger: Tokens.Colors.danger
        }
    }
}

// MARK: Janela

/// Abre, mede, posiciona e fecha o menu: um aberto por vez. Enquanto aberto, as teclas do app
/// vão para ele e um clique fora só fecha (não chega ao que está embaixo), como no macOS.
@MainActor
final class OrbitaMenuPresenter {
    static let shared = OrbitaMenuPresenter()

    private weak var anchor: MenuAnchorView?
    private var provider: (() -> [OrbitaMenuEntry])?
    private var onClose: (() -> Void)?
    private let state = MenuState()
    private var panel: FloatingPanel?
    private var host: NSHostingController<MenuPanelContent>?
    private var container: MenuContainerView?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var pendingRefresh = false
    /// O destaque atual veio do mouse (e não do teclado ou da abertura).
    private var highlightFollowsMouse = false

    var window: NSWindow? { panel }
    var isOpen: Bool { anchor != nil }

    func isOpen(from view: MenuAnchorView) -> Bool { anchor === view }

    func open(from anchor: MenuAnchorView, entries: @escaping () -> [OrbitaMenuEntry], onClose: @escaping () -> Void) {
        close()
        guard anchor.window != nil else {
            onClose()
            return
        }
        TipCenter.shared.hide()
        self.anchor = anchor
        self.provider = entries
        self.onClose = onClose
        state.entries = entries()
        state.highlighted = state.entries.initialHighlight
        state.rowFrames = [:]
        highlightFollowsMouse = false
        layout()
        install(on: anchor.window)
        announceOpened()
    }

    func close() {
        guard anchor != nil else { return }
        panel?.orderOut(nil)
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        anchor = nil
        provider = nil
        state.entries = []
        state.highlighted = nil
        state.rowFrames = [:]
        let done = onClose
        onClose = nil
        done?()
    }

    /// A tela do gatilho redesenhou com o menu aberto: as opções são lidas de novo, depois da
    /// atualização da tela (mudar o menu no meio dela avisaria o SwiftUI).
    func refresh(from anchor: MenuAnchorView, entries: @escaping () -> [OrbitaMenuEntry]) {
        guard self.anchor === anchor else { return }
        provider = entries
        guard !pendingRefresh else { return }
        pendingRefresh = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pendingRefresh = false
                self.reload()
            }
        }
    }

    private func reload() {
        guard isOpen, let provider else { return }
        let entries = provider()
        state.entries = entries
        if let highlighted = state.highlighted, !(entries.indices.contains(highlighted) && entries[highlighted].isSelectable) {
            state.highlighted = nil
        }
        layout()
    }

    // MARK: Medida e posição

    private func layout() {
        guard let anchor, let anchorFrame = anchor.screenFrame,
              let screen = (anchor.window?.screen ?? NSScreen.main)?.visibleFrame
        else { return }
        let host = self.host ?? makeFloatingHost(content(.measuring))
        self.host = host
        let unlimited = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)

        // A largura que a lista quer, entre a do gatilho (ou o mínimo) e o máximo.
        host.rootView = content(.measuring)
        let ideal = host.sizeThatFits(in: unlimited)
        let width = ceil(min(max(ideal.width, anchorFrame.width, Tokens.Size.menuMinWidth), Tokens.Size.menuMaxWidth))
        // A altura nessa largura (o texto comprido quebra), até o máximo.
        host.rootView = content(.fixed(width: width, scrollHeight: nil))
        let natural = ceil(host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        let frame = FloatingPlacement.menu(
            anchor: anchorFrame, size: CGSize(width: width, height: min(natural, Tokens.Size.menuMaxHeight)), screen: screen
        )
        if frame.height < natural {
            host.rootView = content(.fixed(width: frame.width, scrollHeight: frame.height))
        } else if frame.width < width {
            host.rootView = content(.fixed(width: frame.width, scrollHeight: nil))
        }
        let panel = self.panel ?? makePanel(host: host)
        self.panel = panel
        panel.present(in: frame)
    }

    private func content(_ layout: MenuLayout) -> MenuPanelContent {
        MenuPanelContent(state: state, layout: layout) { [weak self] index in self?.choose(index) }
    }

    private func makePanel(host: NSHostingController<MenuPanelContent>) -> FloatingPanel {
        let panel = FloatingPanel(level: .popUpMenu, ignoresMouse: false)
        let container = MenuContainerView(content: host.view)
        container.onHover = { [weak self] point in self?.hover(at: point) }
        self.container = container
        panel.contentView = container
        panel.mouseHandler = { [weak self] event in self?.handleMouse(event) ?? false }
        panel.setAccessibilityTitle("Menu do Órbita")
        return panel
    }

    // MARK: Escolha

    private func choose(_ index: Int) {
        guard state.entries.indices.contains(index), let item = state.entries[index].item, item.isEnabled else { return }
        if item.keepsOpen {
            item.action()
            reload()
        } else {
            close()
            item.action()
        }
    }

    private func move(by delta: Int) {
        highlightFollowsMouse = false
        state.highlighted = state.entries.step(from: state.highlighted, by: delta)
        if let index = state.highlighted, let item = state.entries[index].item { announce(item.spoken) }
    }

    /// O ponto do mouse em pontos da lista (origem em cima).
    private func listPoint(_ event: NSEvent) -> CGPoint? {
        guard let view = host?.view else { return nil }
        let point = view.convert(event.locationInWindow, from: nil)
        return view.isFlipped ? point : CGPoint(x: point.x, y: view.bounds.height - point.y)
    }

    /// O mouse andou sobre a lista (`nil`: saiu dela). Só o movimento troca o destaque: o menu que
    /// abre debaixo do mouse parado mantém a opção escolhida destacada, e sair só apaga o destaque
    /// que veio do mouse.
    private func hover(at point: CGPoint?) {
        guard let point else {
            if highlightFollowsMouse, state.highlighted != nil { state.highlighted = nil }
            return
        }
        let row = state.row(at: point)
        highlightFollowsMouse = true
        if state.highlighted != row { state.highlighted = row }
    }

    /// O clique na lista: apertar destaca a linha, soltar sobre ela escolhe.
    private func handleMouse(_ event: NSEvent) -> Bool {
        let row = listPoint(event).flatMap(state.row(at:))
        switch event.type {
        case .leftMouseDown, .leftMouseDragged:
            state.highlighted = row
        case .leftMouseUp:
            if let row { choose(row) }
        default:
            break
        }
        return true
    }

    /// Setas, Enter, Espaço, Esc e Tab. Um atalho com ⌘ fecha o menu e segue para o app; as
    /// outras teclas param aqui, para não escrever no campo que está embaixo.
    func handleKey(_ event: NSEvent) -> Bool {
        guard isOpen else { return false }
        if event.modifierFlags.contains(.command) {
            close()
            return false
        }
        switch event.keyCode {
        case 125: move(by: 1)
        case 126: move(by: -1)
        case 36, 76, 49:
            if let highlighted = state.highlighted { choose(highlighted) }
        case 53, 48:
            close()
        default:
            break
        }
        return true
    }

    // MARK: Fechar sozinho

    private func install(on window: NSWindow?) {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { event in
            let isConsumed = MainActor.assumeIsolated { OrbitaMenuPresenter.shared.filter(event) }
            return isConsumed ? nil : event
        }
        let center = NotificationCenter.default
        var names: [(Notification.Name, AnyObject?)] = [(NSApplication.didResignActiveNotification, NSApp)]
        if let window {
            for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification, NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification] {
                names.append((name, window))
            }
        }
        observers = names.map { name, object in
            center.addObserver(forName: name, object: object, queue: .main) { _ in
                MainActor.assumeIsolated { OrbitaMenuPresenter.shared.close() }
            }
        }
    }

    /// Um evento do app com o menu aberto: devolve `true` quando ele fica com o menu.
    private func filter(_ event: NSEvent) -> Bool {
        guard isOpen, event.window !== panel else { return false }
        switch event.type {
        case .keyDown:
            return handleKey(event)
        default:
            // Clique ou rolagem fora: fecha, e o que está embaixo não recebe.
            close()
            return true
        }
    }

    // MARK: VoiceOver

    private func announceOpened() {
        let count = state.entries.filter(\.isSelectable).count
        var text = count == 1 ? "Menu, 1 opção" : "Menu, \(count) opções"
        if let index = state.highlighted, let item = state.entries[index].item { text += ". \(item.spoken)" }
        announce(text)
    }

    private func announce(_ text: String) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
    }
}

/// A raiz da janela do menu: segue o mouse em qualquer estado da janela (ela nunca é chave) e
/// diz à lista sobre qual linha ele está.
final class MenuContainerView: NSView {
    var onHover: ((CGPoint?) -> Void)?
    private let content: NSView

    init(content: NSView) {
        self.content = content
        super.init(frame: .zero)
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("MenuContainerView só é criada por código")
    }

    override func mouseMoved(with event: NSEvent) {
        onHover?(point(event))
    }

    override func mouseExited(with event: NSEvent) {
        onHover?(nil)
    }

    private func point(_ event: NSEvent) -> CGPoint {
        let point = content.convert(event.locationInWindow, from: nil)
        return content.isFlipped ? point : CGPoint(x: point.x, y: content.bounds.height - point.y)
    }
}

#if DEBUG
struct OrbitaMenuList_Previews: PreviewProvider {
    static var previews: some View {
        HStack(alignment: .top, spacing: Tokens.Space.s24) {
            // Modelo e esforço, com o aviso do acesso e a opção escolhida destacada.
            OrbitaMenuList(entries: [
                .note("◐ Falta a chave da Anthropic", tone: .attention),
                .divider,
                .header("Modelo"),
                .item("Claude Haiku", detail: "rápido e barato, para quem roda a cada mensagem", trailing: "US$ 1 / 5", isChecked: false) {},
                .item("Claude Sonnet", detail: "equilíbrio entre custo e cuidado", trailing: "US$ 3 / 15", isChecked: true) {},
                .item("Claude Fable", detail: "o mais capaz, para decisões difíceis", trailing: "US$ 15 / 75", isChecked: false) {},
                .header("Esforço"),
                .item("Padrão deste agente", trailing: "médio", isChecked: true) {},
                .item("Baixo", detail: "decide rápido", isChecked: false) {},
            ], highlighted: 4)
            .frame(width: 340)
            // Ações, sem marca: as versões do prompt.
            OrbitaMenuList(entries: [
                .header("Versão atual: v3"),
                .item("Restaurar v2", trailing: "ontem 18:40") {},
                .item("Restaurar v1", trailing: "sem data") {},
            ], highlighted: 1)
            .frame(width: 220)
            // Opção desligada e de perigo.
            OrbitaMenuList(entries: [
                .item("Sem condição", isChecked: true) {},
                .divider,
                .item("Só quando falar de entrega", isChecked: false) {},
                .item("Indisponível agora", isChecked: false, isEnabled: false) {},
                .divider,
                .item("Escrever condição…") {},
            ])
            .frame(width: 240)
        }
        .background(Tokens.Colors.correctionBg)
        .padding(Tokens.Space.s24)
        .background(Tokens.Colors.bg)
    }
}
#endif
