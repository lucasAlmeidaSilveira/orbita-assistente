import SwiftUI
import OrbitaCore

// MARK: Selos

/// Um selo em mono com borda, do cabeçalho de uma demanda: "D4", "ALTA", "IO · EM ANDAMENTO".
public struct BoardTag: View {
    private let text: String
    private let tone: CompanyPresentation.Tone
    private let showsMenuIndicator: Bool
    private let isOpen: Bool

    public init(_ text: String, tone: CompanyPresentation.Tone = .quiet, showsMenuIndicator: Bool = false, isOpen: Bool = false) {
        self.text = text
        self.tone = tone
        self.showsMenuIndicator = showsMenuIndicator
        self.isOpen = isOpen
    }

    private var color: Color { tone == .quiet ? Tokens.Colors.textSecondary : tone.color }

    public var body: some View {
        HStack(spacing: Tokens.Space.s4) {
            Text(text.uppercased())
                .font(Tokens.Fonts.hudLabel)
                .tracking(Tokens.Tracking.legend)
                .lineLimit(1)
            if showsMenuIndicator {
                Image(systemName: "chevron.down").font(Tokens.Fonts.iconClose)
            }
        }
        .foregroundStyle(color)
        .padding(.horizontal, Tokens.Space.s6)
        .frame(height: Tokens.Size.codeTag)
        .background(isOpen ? Tokens.Colors.surfaceSelected : .clear, in: RoundedRectangle(cornerRadius: Tokens.Radius.tag))
        .overlay(
            RoundedRectangle(cornerRadius: Tokens.Radius.tag)
                .strokeBorder(tone == .quiet ? Tokens.Colors.border : color.opacity(Tokens.Opacity.shiftBorder), lineWidth: Tokens.Stroke.hairline)
        )
        .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.tag))
    }
}

/// As esferas de quem está numa conversa de equipe, uma cobrindo um pouco a outra.
public struct ParticipantStack: View {
    private let participants: [Agent]

    public init(_ participants: [Agent]) {
        self.participants = participants
    }

    public var body: some View {
        HStack(spacing: -Tokens.Size.participantOverlap) {
            ForEach(participants) { agent in
                PlanetSphere(color: agent.color, size: Tokens.Size.avatarSmall)
                    .frame(width: Tokens.Size.avatarSmall, height: Tokens.Size.avatarSmall)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(participants.isEmpty ? "Ninguém na conversa" : "Na conversa: \(participants.map(\.planet).joined(separator: ", "))")
    }
}

// MARK: Demanda

/// Uma linha do quadro: o título com a referência, a origem, o responsável e o estado em texto.
/// O clique abre a conversa da demanda.
public struct DemandRow: View {
    private let demand: Demand
    private let detail: String
    private let origin: String
    private let assignee: Agent?
    private let action: () -> Void

    /// `detail`: a segunda linha ("d4 · aberta 09:12"). `origin`: quem criou, como a tela diz.
    public init(_ demand: Demand, detail: String, origin: String, assignee: Agent?, action: @escaping () -> Void) {
        self.demand = demand
        self.detail = detail
        self.origin = origin
        self.assignee = assignee
        self.action = action
    }

    public var body: some View {
        let state = CompanyPresentation.demandState(demand.state)
        Button(action: action) {
            HStack(spacing: Tokens.Space.s16) {
                VStack(alignment: .leading, spacing: Tokens.Space.s3) {
                    Text(demand.title)
                        .font(Tokens.Fonts.bodyLargeMedium)
                        .foregroundStyle(demand.state.isOpen ? Tokens.Colors.textPrimary : Tokens.Colors.textTertiary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(detail)
                        .font(Tokens.Fonts.small)
                        .foregroundStyle(Tokens.Colors.textMuted)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(origin)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .lineLimit(1)
                    .frame(width: Tokens.Size.demandOrigin, alignment: .leading)
                HStack(spacing: Tokens.Space.s8) {
                    if let assignee {
                        PlanetSphere(color: assignee.color, size: Tokens.Size.lumeBar)
                            .frame(width: Tokens.Size.lumeBar, height: Tokens.Size.lumeBar)
                        Text(assignee.planet).font(Tokens.Fonts.body).foregroundStyle(Tokens.Colors.textSecondary).lineLimit(1)
                    } else {
                        Text("ninguém").font(Tokens.Fonts.body).italic().foregroundStyle(Tokens.Colors.textMuted)
                    }
                }
                .frame(width: Tokens.Size.demandAssignee, alignment: .leading)
                HUDLabel(state.text, color: state.tone.color, tracking: Tokens.Tracking.legend)
                    .frame(width: Tokens.Size.demandState, alignment: .leading)
            }
            .padding(.horizontal, Tokens.Space.s16)
            .padding(.vertical, Tokens.Space.s10)
            .frame(minHeight: Tokens.Size.settingRow)
            .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.card).strokeBorder(Tokens.Colors.borderSubtle, lineWidth: Tokens.Stroke.hairline))
            .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.card))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            "\(demand.title), \(demand.ref), prioridade \(demand.priority.label.lowercased()), "
                + "\(assignee.map { "responsável \($0.planet)" } ?? "sem responsável"), \(String(state.text.dropFirst(2)).lowercased()), criada por \(origin)"
        )
        .accessibilityHint("Abre a conversa da demanda")
    }
}

// MARK: Esperando você

/// A faixa da página de um agente com o que ele espera do usuário: uma linha por proposta sem
/// resposta ou demanda em "pede você". O clique na linha abre a conversa em que se responde.
public struct AsksBand: View {
    private let lines: [CompanyPresentation.AskLine]
    private let open: (UUID) -> Void
    @State private var showsAll = false

    /// Quantas linhas a faixa mostra antes do "Mais N".
    public static let limit = 3

    /// `open` recebe o `id` da linha clicada.
    public init(_ lines: [CompanyPresentation.AskLine], open: @escaping (UUID) -> Void) {
        self.lines = lines
        self.open = open
    }

    public var body: some View {
        let hidden = max(0, lines.count - Self.limit)
        VStack(alignment: .leading, spacing: Tokens.Space.s6) {
            HUDLabel(CompanyPresentation.asksTitle(lines.count), color: Tokens.Colors.attention, tracking: Tokens.Tracking.legend)
                .accessibilityLabel(lines.count == 1 ? "Esperando você: 1 item" : "Esperando você: \(lines.count) itens")
                .accessibilityAddTraits(.isHeader)
            ForEach(showsAll ? lines : Array(lines.prefix(Self.limit))) { line in row(line) }
            if hidden > 0 {
                Button { showsAll.toggle() } label: {
                    HUDLabel(showsAll ? "Recolher ⌄" : "Mais \(hidden) ›")
                        .padding(.vertical, Tokens.Space.s4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showsAll ? "Recolher a lista do que espera você" : "Mostrar mais \(hidden) do que espera você")
            }
        }
    }

    /// O título na primeira linha, para os títulos ficarem alinhados; o selo e o detalhe na segunda.
    private func row(_ line: CompanyPresentation.AskLine) -> some View {
        Button { open(line.id) } label: {
            HStack(spacing: Tokens.Space.s12) {
                VStack(alignment: .leading, spacing: Tokens.Space.s4) {
                    Text(line.title)
                        .font(Tokens.Fonts.bodyMedium)
                        .foregroundStyle(Tokens.Colors.textPrimary)
                        .lineLimit(1)
                    HStack(spacing: Tokens.Space.s8) {
                        BoardTag(line.tag, tone: .attention).fixedSize()
                        Text(line.detail)
                            .font(Tokens.Fonts.small)
                            .foregroundStyle(Tokens.Colors.textTertiary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: Tokens.Space.s4) {
                    Text(line.action).font(Tokens.Fonts.captionSemibold)
                    Image(systemName: "chevron.right").font(Tokens.Fonts.iconClose)
                }
                .foregroundStyle(Tokens.Colors.attention)
                .fixedSize()
            }
            .padding(.horizontal, Tokens.Space.s12)
            .padding(.vertical, Tokens.Space.s8)
            .background(Tokens.Colors.attentionCard, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.attentionBorder, lineWidth: Tokens.Stroke.hairline))
            .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.control))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.spoken)
        .accessibilityHint("Abre a conversa")
        .accessibilityAddTraits(.isButton)
    }
}

#if DEBUG
struct CompanyBoard_Previews: PreviewProvider {
    static let io = Agent(id: AgentID("io"), planet: "Io", role: "Desenvolvimento", context: "…", color: .cyan)
    static let tita = Agent(id: AgentID("tita"), planet: "Titã", role: "Engenharia de prompt", context: "…", color: .violet)

    static func demand(_ number: Int, _ title: String, _ priority: Demand.Priority, _ assignee: AgentID?, _ state: Demand.State) -> Demand {
        Demand(number: number, title: title, origin: .user, priority: priority, assignee: assignee, state: state, conversationID: UUID())
    }

    static var previews: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            HStack(spacing: Tokens.Space.s8) {
                BoardTag("d4")
                BoardTag("Urgente", tone: .danger, showsMenuIndicator: true)
                BoardTag("Alta", tone: .attention, showsMenuIndicator: true, isOpen: true)
                BoardTag("Io · em andamento", showsMenuIndicator: true)
                BoardTag("PR #12 · aberto", tone: .attention, showsMenuIndicator: true)
                BoardTag("PR #9 · aceito", tone: .active, showsMenuIndicator: true)
                Spacer()
                ParticipantStack([tita, io])
            }
            DemandRow(demand(6, "Helper cai ao desconectar o WhatsApp", .urgent, io.id, .inProgress), detail: "d6 · aberta 09:12", origin: "Você", assignee: io) {}
            DemandRow(demand(4, "Lume cria agentes vagos", .high, io.id, .needsYou), detail: "d4 · aberta 08:40 · PR #12 aberto", origin: "Lume", assignee: io) {}
            DemandRow(demand(5, "Revisar o contexto da Europa", .normal, tita.id, .queued), detail: "d5 · aberta ontem", origin: "Titã", assignee: tita) {}
            DemandRow(demand(7, "Ver por que o anel da barra de menus pisca quando o plano está perto do limite", .normal, nil, .new), detail: "d7 · aberta 10:02", origin: "Lume", assignee: nil) {}
            DemandRow(demand(2, "Definir o tom das respostas", .low, tita.id, .done), detail: "d2 · aberta 02/12 14:10", origin: "Você", assignee: tita) {}
            DemandRow(demand(3, "Ideia antiga", .low, nil, .discarded), detail: "d3 · aberta 01/12 09:00", origin: "Europa", assignee: nil) {}
        }
        .padding(Tokens.Space.s24)
        .frame(width: Tokens.Size.boardColumn)
        .background(Tokens.Colors.bg)
        .preferredColorScheme(.dark)
        .previewDisplayName("Empresa · quadro de demandas")
        asks(2).previewDisplayName("Empresa · esperando você")
        asks(1).previewDisplayName("Empresa · esperando você, um item")
        asks(5).previewDisplayName("Empresa · esperando você, mais que o limite")
    }

    static func asks(_ count: Int) -> some View {
        let lines: [CompanyPresentation.AskLine] = [
            .init(id: UUID(), tag: "Alteração de código", title: "Lume cria agentes vagos", detail: "d1 · # Lume cria agentes vagos · 09:12", action: "Responder", spoken: "Proposta de alteração de código: Lume cria agentes vagos"),
            .init(id: UUID(), tag: "d6", title: "Corrigir o atalho da busca", detail: "PR #12 aberto · o merge é seu, no GitHub", action: "Abrir conversa", spoken: "Demanda 6, Corrigir o atalho da busca, pede você"),
            .init(id: UUID(), tag: "Decisão", title: "Vale a mesma linha para os outros agentes que rodam teste, ou só para o Io?", detail: "d3 · # Revisar o contexto do Io · 09:14", action: "Responder", spoken: "Proposta de decisão"),
            .init(id: UUID(), tag: "d8", title: "Trocar a fonte do relatório", detail: "Io: Qual das duas fontes você prefere no título?", action: "Abrir conversa", spoken: "Demanda 8"),
            .init(id: UUID(), tag: "d9", title: "Publicar a página nova", detail: "Io: Posso publicar hoje ou espero a revisão?", action: "Abrir conversa", spoken: "Demanda 9"),
        ]
        return AsksBand(Array(lines.prefix(count))) { _ in }
            .padding(Tokens.Space.s24)
            .frame(width: Tokens.Size.conversationColumn)
            .background(Tokens.Colors.bg)
            .preferredColorScheme(.dark)
    }
}
#endif
