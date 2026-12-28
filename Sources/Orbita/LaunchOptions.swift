import AppKit
import Foundation
import UniformTypeIdentifiers
import OrbitaCore
import OrbitaDesign

/// Opções de linha de comando, para conferir a interface sem clicar:
///
///     Orbita                             a empresa de verdade, pelo Helper
///     Orbita --demo                      a empresa do desenho (Ceres, Titã, Io e Europa), sem Helper;
///                                        o mesmo que --demo=empresa
///     Orbita --demo=empresa-vazia        a empresa no primeiro dia: só o Lume
///     Orbita --plano=<estado>            na demonstração, os limites do Claude Code nesse estado: normal,
///                                        elevado, critico, erro-numeros, erro, carregando ou desconectado
///     Orbita --claude-code=<estado>      na demonstração, o Claude Code nesse estado: conectado, sem-login,
///                                        vencido, nao-instalado, outra-credencial, aceita, limite, reserva
///                                        ou reserva-recusada
///     Orbita --celular=<estado>          na demonstração, o cartão Celular dos Ajustes nesse estado: sem-celular,
///                                        codigo, pareado ou erro (sem a opção, desligado)
///     Orbita --screen=<tela>             onde a janela abre: ceu, orbitas, demandas, propostas, aprendizados, nova-conversa, ajustes,
///                                        agente:<id> (a conversa direta), ficha:<id>, conversa:<número>,
///                                        pr:<número da demanda> (a conversa dela com o painel Revisar PR
///                                        do primeiro PR aberto; a captura é do painel)
///     Orbita --screen=nova-orbita        a folha de criar uma órbita (editar-orbita: a de editar a original)
///     Orbita --orbita=<id>               a órbita em que a janela abre; na demonstração: origem, pessoal ou estudos
///     Orbita --screen=barra              abre o painel da barra de menus (pelo item de verdade) e captura o painel;
///                                        os cliques de --click caem no painel
///     Orbita --screen=painel             abre o painel de comando (o do ⌥Espaço) e captura o painel
///     Orbita --screen=comandos           abre o ⌘K dentro da janela
///     Orbita --window=fechada            fecha a janela ao abrir: o app fica só na barra de menus;
///                                        com --snapshot, reabre pela barra antes da captura
///     Orbita --snapshot=<arquivo.png>    grava uma captura da janela e sai
///     Orbita --size=<largura>x<altura>   tamanho da janela (até o tamanho da tela)
///     Orbita --scroll=fim                na ficha e nos Ajustes, rola até o fim da tela;
///                                        --scroll=skills leva os Ajustes ao cartão Skills
///                                        --scroll=apis leva os Ajustes ao cartão APIs
///                                        --scroll=conectores leva os Ajustes ao cartão Conectores
///                                        --scroll=celular leva os Ajustes ao cartão Celular
///     Orbita --lume=<mensagem>           manda essa mensagem na conversa que a janela abre; pode repetir:
///                                        cada uma sai depois da resposta à anterior
///     Orbita --click=<x>,<y>             clica nesse ponto da janela (origem no canto de cima à esquerda);
///                                        pode repetir: os cliques acontecem na ordem; com um menu
///                                        aberto, o clique em cima dele cai nele, e fora dele só fecha;
///                                        se um deles abre uma folha, a captura é da folha
///     Orbita --drag=<x>,<y>><x>,<y>      depois dos cliques, arrasta de um ponto ao outro da janela e solta
///     Orbita --segura                    com --drag, não solta antes da captura
///     Orbita --hover=<x>,<y>             no fim, mostra o balão de ajuda do que está nesse ponto,
///                                        como o mouse parado ali; a captura junta o balão e o menu
///                                        abertos por cima da janela
///     Orbita --type=<texto>              digita no campo que tem o foco (painel, ⌘K), tecla por tecla
///     Orbita --colar=<arquivo>           depois de digitar, copia a imagem desse arquivo numa área de
///                                        transferência só da captura (a do usuário fica como está) e
///                                        aperta ⌘V no campo com o foco; diz no stderr se o campo anexou
///     Orbita --key=<tecla>               depois de digitar: down, up, left, right, enter, esc, space, tab,
///                                        delete, cmd-k, cmd-1, cmd-2, cmd-z ou uma letra (l, t); pode repetir
///     Orbita --tab-tour=<n>              depois das teclas, aperta Tab n vezes e diz no stderr onde o foco
///                                        parou a cada uma: é como se confere a ordem do Tab de uma tela
///     Orbita --atalho                    registra o ⌥Espaço mesmo numa captura (que por padrão não o toma),
///                                        para ver no painel da barra se o sistema aceitou o registro
///     Orbita --still                     sem animações em ciclo
///     Orbita --measure=<segundos>        antes da captura, fica esse tempo parado e diz no stderr quanto
///                                        de CPU o app gastou nele (com o painel aberto, se foi pedido)
///
/// Os valores vão colados com `=`: um argumento solto seria lido pelo AppKit como arquivo
/// para abrir, e o app não criaria a janela.
struct LaunchOptions: Sendable {
    /// `--demo`, `--demo=empresa` e `--demo=empresa-vazia`: a empresa em memória, sem Helper.
    var demo: DemoCompanyClient.Sample?
    /// Onde a janela abre.
    var route = CompanyRoute.lume
    /// `--screen=conversa:<número>`: a conversa que a janela abre quando o retrato chegar.
    var conversation: Int?
    /// `--screen=nova-orbita` e `--screen=editar-orbita`: a folha de criar, ou a de editar a original.
    var orbitEditor: OrbitsModel.Editor?
    /// `--orbita=<id>`: a órbita em que a janela abre.
    var orbit: String?
    /// `--screen=pr:<número da demanda>`: o painel Revisar PR do primeiro PR aberto dela.
    var review: Int?
    /// `--plano=<estado>`: os limites do Claude Code na demonstração.
    var plan: DemoCompany.PlanSample?
    /// `--claude-code=<estado>`: o Claude Code na demonstração.
    var claudeCode: DemoCompany.ClaudeCodeSample?
    var still = false
    var snapshot: URL?
    var clicks: [CGPoint] = []
    /// `--drag=<x>,<y>><x>,<y>`: de onde a onde arrastar, depois dos cliques.
    var drag: (from: CGPoint, to: CGPoint)?
    /// `--segura`: o arraste fica sem soltar na captura.
    var holdsDrag = false
    /// `--hover=<x>,<y>`: o ponto da janela cujo balão de ajuda aparece antes da captura.
    var hover: CGPoint?
    /// `--measure=<segundos>`: quanto tempo medir a CPU com a tela parada, antes da captura.
    var measure: Double?
    var click: CGPoint? { clicks.first }
    var size: CGSize?
    /// `--scroll=fim`: a ficha e os Ajustes rolam até o fim da tela. `--scroll=skills`: os Ajustes vão ao cartão Skills.
    /// `--scroll=apis` e `--scroll=conectores`: os Ajustes vão ao cartão APIs ou ao Conectores.
    var scroll: String?
    /// `--celular=<estado>`: o celular da demonstração.
    var phone = PhoneState()
    /// Mensagens à conversa que a janela abre, em ordem.
    var lume: [String] = []
    /// `--screen=barra`: a captura é do painel da barra de menus, aberto pelo item da barra.
    var showsMenuBarPanel = false
    /// `--window=fechada`: a janela fecha logo depois de abrir.
    var startsClosed = false
    /// `--screen=painel`: a captura é do painel de comando, aberto como o ⌥Espaço abre.
    var showsCommandPanel = false
    /// `--screen=comandos`: o ⌘K aberto dentro da janela.
    var showsPalette = false
    /// `--type=<texto>`: o que digitar no campo com o foco.
    var typed: String?
    /// `--colar=<arquivo>`: a imagem que o ⌘V cola no campo, depois do texto.
    var paste: URL?
    /// `--key=<tecla>`: teclas depois do texto, na ordem.
    var keys: [String] = []
    /// `--tab-tour=<n>`: depois das teclas, aperta Tab n vezes e diz onde o foco parou a cada uma.
    var tabTour = 0
    /// `--atalho`: registra o ⌥Espaço mesmo com `--snapshot`.
    var forcesHotKey = false

    static let current = LaunchOptions(arguments: Array(CommandLine.arguments.dropFirst()))

    /// O celular da demonstração em cada estado do cartão.
    static func phone(_ name: String) -> PhoneState {
        let bot = DemoHelperClient.demoBot
        switch name {
        case "sem-celular": return PhoneState(stage: .unpaired, bot: bot)
        case "codigo": return PhoneState(stage: .pairing(code: "418207", until: Date().addingTimeInterval(PhoneLimits.pairingWindow)), bot: bot)
        case "pareado": return PhoneState(stage: .on, bot: bot)
        case "erro": return PhoneState(stage: .on, bot: bot, problem: "O Telegram não respondeu a tempo.")
        default: return PhoneState()
        }
    }

    init(arguments: [String]) {
        for argument in arguments {
            let parts = argument.split(separator: "=", maxSplits: 1).map(String.init)
            let value = parts.count == 2 ? parts[1] : nil
            switch (parts.first, value) {
            case ("--demo", nil): demo = .team
            case ("--demo", let name?): demo = DemoCompanyClient.Sample(rawValue: name) ?? .team
            case ("--plano", let name?): plan = DemoCompany.PlanSample(option: name)
            case ("--claude-code", let name?): claudeCode = DemoCompany.ClaudeCodeSample(option: name)
            case ("--screen", "orbitas"?): route = .orbits
            case ("--screen", "ceu"?): route = .sky
            case ("--screen", "nova-orbita"?): orbitEditor = .create
            case ("--screen", "editar-orbita"?): orbitEditor = .edit(.origin)
            case ("--orbita", let name?): orbit = name
            case ("--screen", "ajustes"?): route = .settings
            case ("--screen", "demandas"?): route = .demands
            case ("--screen", "propostas"?): route = .proposals
            case ("--screen", "aprendizados"?): route = .lessons
            case ("--screen", "nova-conversa"?): route = .newConversation
            case ("--screen", "barra"?): showsMenuBarPanel = true
            case ("--screen", "painel"?): showsCommandPanel = true
            case ("--screen", "comandos"?): showsPalette = true
            case ("--screen", let name?) where name.hasPrefix("conversa:"):
                conversation = Int(name.dropFirst("conversa:".count))
            case ("--screen", let name?) where name.hasPrefix("pr:"):
                review = Int(name.dropFirst("pr:".count))
            case ("--screen", let name?) where name.hasPrefix("agente:"):
                route = .agent(AgentID(String(name.dropFirst("agente:".count))), .chat)
            case ("--screen", let name?) where name.hasPrefix("ficha:"):
                route = .agent(AgentID(String(name.dropFirst("ficha:".count))), .ficha)
            case ("--still", nil): still = true
            case ("--measure", let seconds?): measure = Double(seconds)
            case ("--atalho", nil): forcesHotKey = true
            case ("--snapshot", let path?): snapshot = URL(fileURLWithPath: path)
            case ("--click", let point?):
                let numbers = point.split(separator: ",").compactMap { Double($0) }
                if numbers.count == 2 { clicks.append(CGPoint(x: numbers[0], y: numbers[1])) }
            case ("--drag", let path?):
                let ends = path.split(separator: ">").map { $0.split(separator: ",").compactMap { Double($0) } }
                if ends.count == 2, ends.allSatisfy({ $0.count == 2 }) {
                    drag = (CGPoint(x: ends[0][0], y: ends[0][1]), CGPoint(x: ends[1][0], y: ends[1][1]))
                }
            case ("--segura", nil): holdsDrag = true
            case ("--hover", let point?):
                let numbers = point.split(separator: ",").compactMap { Double($0) }
                if numbers.count == 2 { hover = CGPoint(x: numbers[0], y: numbers[1]) }
            case ("--type", let text?): typed = text
            case ("--colar", let path?): paste = URL(fileURLWithPath: path)
            case ("--key", let name?): keys.append(name)
            case ("--tab-tour", let count?): tabTour = Int(count) ?? 0
            case ("--window", "fechada"?): startsClosed = true
            case ("--lume", let text?): lume.append(text)
            case ("--scroll", let name?): scroll = name
            case ("--celular", let name?): phone = Self.phone(name)
            case ("--size", let text?):
                let numbers = text.split(separator: "x").compactMap { Double($0) }
                if numbers.count == 2 { size = CGSize(width: numbers[0], height: numbers[1]) }
            default: break
            }
        }
    }
}

/// Roda as ações pedidas na linha de comando, captura a janela e encerra o app.
@MainActor
enum SnapshotRunner {
    /// A janela já foi fechada por `--window=fechada` nesta execução.
    private static var didClose = false

    /// O que a captura precisa saber do que está na janela.
    struct Host {
        var isConnected: @MainActor () -> Bool
        /// Guarda o estado de agora e devolve como perguntar se ele mudou (um clique que muda o
        /// sistema é esperado).
        var watch: @MainActor () -> (@MainActor () -> Bool)
        /// O painel ⌥Espaço.
        var commandPanel: CommandPanelController?
    }

    static func run(_ options: LaunchOptions, host: Host, router: AppRouter) async {
        let commandPanel = host.commandPanel
        if options.startsClosed, !didClose {
            didClose = true
            // Fora da tarefa da janela: fechar a janela cancela a tarefa dela.
            Task { @MainActor in
                await wait(seconds: 15) { host.isConnected() }
                router.window?.close()
                try? await Task.sleep(for: .milliseconds(600))
                // Sem captura, o app fica só na barra de menus. Com captura, volta por onde a barra abre.
                if options.snapshot != nil { router.open() }
            }
            return
        }
        guard let destination = options.snapshot else { return }
        await wait(seconds: 15) { host.isConnected() }
        if let size = options.size, let window = mainWindow(router) {
            window.setFrame(NSRect(origin: window.frame.origin, size: size), display: true)
        }
        // A janela onde caem os cliques e de onde sai a captura.
        var target = mainWindow(router)
        if options.showsMenuBarPanel {
            target = await openMenuBarPanel()
            if target == nil { FileHandle.standardError.write(Data("o painel da barra de menus não abriu\n".utf8)) }
        }
        if options.showsCommandPanel, let commandPanel {
            // O mesmo caminho do atalho: o ⌥Espaço chama `toggle()`.
            commandPanel.toggle()
            await wait(seconds: 3) { commandPanel.isVisible }
            target = commandPanel.window
        }

        if !options.clicks.isEmpty {
            // As telas carregam os próprios dados depois de conectar: espera o alvo existir.
            try? await Task.sleep(for: .milliseconds(600))
        }
        for point in options.clicks {
            let changed = host.watch()
            click(at: point, in: target)
            // Um clique que muda o sistema é esperado; os outros só mudam a tela.
            await wait(seconds: options.clicks.count == 1 ? 5 : 0.8) { changed() }
        }
        if let drag = options.drag {
            if options.clicks.isEmpty { try? await Task.sleep(for: .milliseconds(600)) }
            let changed = host.watch()
            await self.drag(from: drag.from, to: drag.to, releases: !options.holdsDrag, in: target)
            // Soltar num planeta que aceita liga: espera a lista nova voltar do Helper.
            if options.holdsDrag {
                try? await Task.sleep(for: .milliseconds(300))
            } else {
                await wait(seconds: 3) { changed() }
            }
        }
        if options.typed != nil || options.paste != nil || !options.keys.isEmpty || options.tabTour > 0 {
            // O campo ganha o foco e as tarefas abertas chegam logo depois de o painel abrir.
            try? await Task.sleep(for: .milliseconds(600))
            // Com uma folha aberta, as teclas são dela.
            if let sheet = target?.attachedSheet { target = sheet }
            reportFocus("antes das teclas", in: target)
            for character in options.typed ?? "" {
                key(String(character), code: 0, in: target)
            }
            if let file = options.paste { paste(file, in: target) }
            for name in options.keys {
                try? await Task.sleep(for: .milliseconds(150))
                switch name {
                case "down": key("\u{F701}", code: 125, in: target)
                case "up": key("\u{F700}", code: 126, in: target)
                case "enter": key("\r", code: 36, in: target)
                case "esc": key("\u{1B}", code: 53, in: target)
                case "left": key("\u{F702}", code: 123, in: target)
                case "right": key("\u{F703}", code: 124, in: target)
                case "space": key(" ", code: 49, in: target)
                case "tab": key("\t", code: 48, in: target)
                case "delete": key("\u{7F}", code: 51, in: target)
                case "cmd-k": shortcut("k", code: 40, in: target)
                case "cmd-1": shortcut("1", code: 18, in: target)
                case "cmd-2": shortcut("2", code: 19, in: target)
                case "cmd-z": shortcut("z", code: 6, in: target)
                case let letter where letter.count == 1: key(letter, code: 0, in: target)
                default: FileHandle.standardError.write(Data("tecla desconhecida: \(name)\n".utf8))
                }
            }
            try? await Task.sleep(for: .milliseconds(400))
            reportFocus("depois das teclas", in: target)
            for step in 0..<options.tabTour {
                key("\t", code: 48, in: target)
                try? await Task.sleep(for: .milliseconds(120))
                reportFocus("no Tab \(step + 1)", in: target)
            }
        }
        if options.showsCommandPanel, let commandPanel {
            FileHandle.standardError.write(Data("painel de comando \(commandPanel.isVisible ? "aberto" : "fechado")\n".utf8))
        }
        if OrbitaFloating.isMenuOpen {
            let menu = OrbitaFloating.windows.first
            FileHandle.standardError.write(Data("menu aberto \(menu.map { "\($0.frame)" } ?? "sem janela") na janela \(target?.frame ?? .zero)\n".utf8))
        }
        if let point = options.hover, let target {
            // A janela assenta primeiro (o painel da barra abre sem tamanho); o balão aparece na
            // hora, sem o tempo do mouse parado.
            try? await Task.sleep(for: .milliseconds(600))
            if OrbitaFloating.showTip(at: point, in: target), let tip = OrbitaFloating.windows.last {
                FileHandle.standardError.write(Data("balão de ajuda \(tip.isVisible ? "aberto" : "escondido") em \(tip.frame) na janela \(target.frame)\n".utf8))
            } else {
                FileHandle.standardError.write(Data("nenhum balão de ajuda em \(Int(point.x)),\(Int(point.y))\n".utf8))
            }
        }
        // Deixa a janela assentar (fontes, decisões recentes, botões de janela).
        try? await Task.sleep(for: .milliseconds(900))
        if let seconds = options.measure, seconds > 0 {
            let before = cpuSeconds()
            try? await Task.sleep(for: .seconds(seconds))
            let used = cpuSeconds() - before
            let line = String(format: "CPU em %.0f s com a tela parada: %.3f s (%.1f %%)\n", seconds, used, used / seconds * 100)
            FileHandle.standardError.write(Data(line.utf8))
        }

        // Um clique no painel pode ter levado à janela (que fecha o painel): a captura segue para ela.
        if let panel = target, !panel.isVisible { target = mainWindow(router) }
        // ...ou ao painel de comando, que fica por cima de tudo.
        if let commandPanel, commandPanel.isVisible { target = commandPanel.window }
        // ...ou abriu uma folha (o editor de projeto): a captura é dela. A folha do SwiftUI não
        // aparece no `attachedSheet` da janela.
        if let sheet = target?.attachedSheet ?? NSApp.windows.first(where: { $0.isSheet && $0.isVisible }) { target = sheet }
        let saved = capture(target, to: destination)
        FileHandle.standardError.write(Data((saved ? "captura gravada em \(destination.path)\n" : "não consegui capturar a janela\n").utf8))
        exit(saved ? EXIT_SUCCESS : EXIT_FAILURE)
    }

    private static func wait(seconds: Double, until condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// A janela do app. O item da barra de menus também é uma janela visível: não serve.
    private static func mainWindow(_ router: AppRouter) -> NSWindow? {
        if let window = router.window, window.isVisible { return window }
        return NSApp.windows.first { $0.isVisible && $0.contentView != nil && $0.styleMask.contains(.titled) }
    }

    /// Clica no item da barra de menus e devolve a janela do painel que abriu.
    private static func openMenuBarPanel() async -> NSWindow? {
        guard MenuBarItem.button != nil else { return nil }
        let known = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        MenuBarItem.toggle()
        var panel: NSWindow?
        await wait(seconds: 3) {
            panel = NSApp.windows.first { $0.isVisible && $0.contentView != nil && !known.contains(ObjectIdentifier($0)) }
            return panel != nil
        }
        return panel
    }

    /// Diz no stderr quem tem o foco do teclado na janela: é como a captura confere a ordem do Tab.
    private static func reportFocus(_ moment: String, in window: NSWindow?) {
        guard let window else { return }
        let responder = window.firstResponder
        var text = responder.map { String(describing: type(of: $0)) } ?? "ninguém"
        if let view = responder as? NSView {
            let frame = view.convert(view.bounds, to: nil)
            // Em pontos da janela, com a origem em cima, como os cliques de --click.
            text += " em x=\(Int(frame.minX)) y=\(Int(window.frame.height - frame.maxY)) \(Int(frame.width))×\(Int(frame.height))"
        }
        FileHandle.standardError.write(Data("foco \(moment): \(text)\n".utf8))
    }

    /// Entrega uma tecla à janela, como se viesse do teclado: vai para quem tem o foco nela. Com
    /// um menu aberto, vai para o menu, como o monitor de teclas dele faria.
    private static func key(_ characters: String, code: UInt16, in window: NSWindow?) {
        guard let window else { return }
        if let down = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ), OrbitaFloating.handleKey(down) {
            return
        }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            ) else { continue }
            window.sendEvent(event)
        }
    }

    /// `--colar`: copia a imagem do arquivo numa área de transferência só da captura e aperta ⌘V na
    /// janela, pelo que o monitor de teclas do campo chama (`AttachmentPaste.handle`). Se o campo não
    /// anexa, a tecla para ali: não chega ao Colar de verdade, que leria a área do usuário.
    private static func paste(_ file: URL, in window: NSWindow?) {
        let board = NSPasteboard(name: NSPasteboard.Name("dev.orbita.captura"))
        defer { board.releaseGlobally() }
        board.clearContents()
        if let data = try? Data(contentsOf: file), let type = UTType(filenameExtension: file.pathExtension) {
            board.setData(data, forType: NSPasteboard.PasteboardType(type.identifier))
        }
        AttachmentPaste.pasteboard = board
        guard let window, let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "v",
            charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9
        ) else { return }
        let attached = AttachmentPaste.handle(event)
        FileHandle.standardError.write(Data((attached ? "o ⌘V anexou o que foi colado\n" : "o ⌘V não anexou nada\n").utf8))
    }

    /// Entrega um atalho com ⌘ à janela, pelo caminho dos atalhos de teclado.
    private static func shortcut(_ characters: String, code: UInt16, in window: NSWindow?) {
        guard let window, let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ) else { return }
        // Como no teclado: o que a janela não trata vai à barra de menus.
        if !window.performKeyEquivalent(with: event), NSApp.mainMenu?.performKeyEquivalent(with: event) != true {
            FileHandle.standardError.write(Data("ninguém tratou o atalho ⌘\(characters.uppercased())\n".utf8))
        }
    }

    /// Entrega um clique de mouse à janela, como se viesse do sistema: passa pelo teste de
    /// acerto e pelo botão de verdade.
    /// Tempo de CPU (usuário e sistema) que este processo já gastou.
    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    private static func click(at point: CGPoint, in window: NSWindow?) {
        // Com um menu aberto, como no mouse de verdade: em cima dele o clique cai nele; fora, só fecha.
        if OrbitaFloating.isMenuOpen, let window {
            let onScreen = window.convertPoint(toScreen: NSPoint(x: point.x, y: window.frame.height - point.y))
            guard let menu = OrbitaFloating.menuWindow(at: onScreen) else {
                OrbitaFloating.closeMenu()
                return
            }
            let inMenu = menu.convertPoint(fromScreen: onScreen)
            let menuPoint = CGPoint(x: inMenu.x, y: menu.frame.height - inMenu.y)
            mouse(.leftMouseDown, at: menuPoint, in: menu)
            mouse(.leftMouseUp, at: menuPoint, in: menu)
            return
        }
        // Um campo de texto acompanha o mouse num laço dele, que espera o soltar na fila de eventos:
        // entregue depois, o soltar não chegaria, e a captura ficaria parada ali.
        if let window, let up = mouseEvent(.leftMouseUp, at: point, in: window), isTextField(at: up.locationInWindow, in: window) {
            NSApp.postEvent(up, atStart: false)
            mouse(.leftMouseDown, at: point, in: window)
            return
        }
        mouse(.leftMouseDown, at: point, in: window)
        mouse(.leftMouseUp, at: point, in: window)
    }

    private static func isTextField(at location: NSPoint, in window: NSWindow) -> Bool {
        let hit = window.contentView?.superview?.hitTest(location)
        return hit is NSTextField || hit is NSText
    }

    /// Aperta em `start`, arrasta em passos curtos até `end` e, com `releases`, solta lá.
    private static func drag(from start: CGPoint, to end: CGPoint, releases: Bool, in window: NSWindow?) async {
        mouse(.leftMouseDown, at: start, in: window)
        let steps = 12
        for step in 1...steps {
            try? await Task.sleep(for: .milliseconds(16))
            let progress = CGFloat(step) / CGFloat(steps)
            let point = CGPoint(x: start.x + (end.x - start.x) * progress, y: start.y + (end.y - start.y) * progress)
            mouse(.leftMouseDragged, at: point, in: window)
        }
        guard releases else { return }
        try? await Task.sleep(for: .milliseconds(16))
        mouse(.leftMouseUp, at: end, in: window)
    }

    /// Um evento do mouse num ponto da janela (origem no canto de cima à esquerda).
    private static func mouse(_ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow?) {
        guard let window, let event = mouseEvent(type, at: point, in: window) else { return }
        window.sendEvent(event)
    }

    private static func mouseEvent(_ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type, location: NSPoint(x: point.x, y: window.frame.height - point.y), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
        )
    }

    private static func capture(_ window: NSWindow?, to destination: URL) -> Bool {
        guard let window,
              let view = window.contentView?.superview ?? window.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return false }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        drawFloating(over: window, into: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: destination)) != nil
    }

    /// O menu e o balão abertos são janelas à parte: a captura os desenha por cima da janela, no
    /// lugar em que estão na tela (sem a sombra, que é do sistema).
    private static func drawFloating(over window: NSWindow, into bitmap: NSBitmapImageRep) {
        let floating = OrbitaFloating.windows.filter { $0.frame.intersects(window.frame) }
        guard !floating.isEmpty, let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        for panel in floating {
            guard let content = panel.contentView,
                  let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds)
            else { continue }
            content.cacheDisplay(in: content.bounds, to: rep)
            let origin = NSPoint(x: panel.frame.minX - window.frame.minX, y: panel.frame.minY - window.frame.minY)
            rep.draw(in: NSRect(origin: origin, size: panel.frame.size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}
