import Foundation
import Observation
import OrbitaCore
import OrbitaDesign

/// O painel de comando: o texto, os resultados, a linha escolhida e a execução.
/// É o mesmo modelo no painel ⌥Espaço (fora da janela) e no ⌘K (dentro dela). Buscar e escolher
/// não pedem nada a ninguém: os comandos saem do estado que a janela já tem.
@Observable
@MainActor
final class CommandPaletteModel {
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            selection = 0
            problem = nil
        }
    }

    private(set) var selection = 0
    private(set) var problem: String?
    private(set) var isRunning = false
    private(set) var openings = 0
    /// `true` quando o sistema recusou o registro do ⌥Espaço: o painel segue abrindo pela barra
    /// de menus, e a linha de lá avisa.
    var shortcutUnavailable = false

    @ObservationIgnored private let single: CompanyModel
    @ObservationIgnored private let orbits: OrbitsModel?
    /// A empresa da órbita aberta.
    var company: CompanyModel { orbits?.current.company ?? single }
    /// Leva a janela a uma tela (abrindo a janela, se preciso).
    @ObservationIgnored var navigate: @MainActor (AppDestination) -> Void
    @ObservationIgnored var close: @MainActor () -> Void = {}
    /// Traz a janela, para o painel de fora dela: trocar de órbita e criar uma acontecem lá.
    @ObservationIgnored var showWindow: @MainActor () -> Void = {}

    init(company: CompanyModel, orbits: OrbitsModel? = nil, navigate: @escaping @MainActor (AppDestination) -> Void = { _ in }) {
        single = company
        self.orbits = orbits
        self.navigate = navigate
    }

    var commands: [Command] {
        var input = CommandCatalog.Input(company.snapshot)
        input.kaggle = company.kaggle
        if let orbits {
            input.otherOrbits = orbits.orbits.filter { $0.id != orbits.currentID }.map { orbit in
                (orbit, OrbitPresentation.line(orbits.facts(of: orbit.id)).text)
            }
        }
        return CommandCatalog.commands(input)
    }
    var results: [Command] { CommandCatalog.results(for: query, in: commands) }

    var selected: Command? {
        let list = results
        return list.indices.contains(selection) ? list[selection] : list.first
    }

    var isOnline: Bool { company.isConnected }

    func opened() async {
        query = ""
        selection = 0
        problem = nil
        openings += 1
    }

    /// ↑ e ↓: anda pela lista e dá a volta nas pontas.
    func move(_ delta: Int) {
        let count = results.count
        guard count > 0 else { return }
        selection = ((selection + delta) % count + count) % count
    }

    /// Enter: executa a linha escolhida (ou a que foi clicada). Fecha o painel quando dá certo.
    func run(_ command: Command? = nil) async {
        guard !isRunning, let command = command ?? selected else { return }
        isRunning = true
        defer { isRunning = false }
        problem = nil
        switch command.action {
        case .go(let route):
            finish(.company(route))
        case .open(let conversation):
            finish(.conversation(conversation))
        case .switchOrbit(let id):
            close()
            orbits?.select(id)
            showWindow()
        case .newOrbit:
            close()
            orbits?.editor = .create
            showWindow()
        case .askLume(let text):
            guard isOnline else {
                problem = "O Helper precisa estar no ar para falar com o Lume."
                return
            }
            finish(.lume([text]))
        case .setShift(let isOn):
            guard isOnline else {
                problem = "O Helper precisa estar no ar para mudar o expediente."
                return
            }
            await company.setShift(isOn)
            settle()
        case .selectEngine(let usesKaggle):
            guard isOnline else {
                problem = "O Helper precisa estar no ar para trocar quem responde."
                return
            }
            await company.selectEngine(usesKaggle: usesKaggle)
            settle()
        case .answer(let id, let approve):
            guard let proposal = company.snapshot.proposals.first(where: { $0.id == id }) else {
                problem = "Essa proposta já foi respondida."
                return
            }
            await company.answer(proposal, with: approve ? .approve : .reject)
            settle()
        }
    }

    private func finish(_ destination: AppDestination) {
        close()
        navigate(destination)
    }

    /// Depois de um comando que muda a empresa sem trocar de tela: o motivo, se o Helper recusou.
    private func settle() {
        if let notice = company.notice {
            problem = notice
        } else {
            close()
        }
    }
}
