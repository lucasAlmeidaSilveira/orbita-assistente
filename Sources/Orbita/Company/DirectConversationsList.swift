import SwiftUI
import OrbitaCore
import OrbitaDesign

/// As conversas diretas de um agente, na aba Conversa da página dele: "Nova conversa", a Geral
/// (onde chegam os pedidos do Lume, o WhatsApp e a rotina) e as de assunto, da mais recente para a
/// mais antiga. Cada uma se renomeia e se exclui; a Geral só se limpa. Embaixo, as demandas em que
/// ele está, as abertas e depois as encerradas, cada uma com o estado em texto.
struct DirectConversationsList: View {
    let model: CompanyModel
    let agent: Agent
    /// Abre a conversa de uma demanda.
    let openDemand: (UUID) -> Void

    @State private var hovered: UUID?
    @State private var renaming: Conversation?
    @State private var titleDraft = ""
    @State private var deleting: Conversation?
    @State private var showsConversations = false
    @State private var showsClosed = true

    private var choice: CompanyModel.DirectChoice? { model.directChoice(for: agent.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s4) {
            newButton
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    conversations
                    demands
                }
            }
        }
        .padding(Tokens.Space.s12)
        .frame(width: Tokens.Size.directList)
        .frame(maxHeight: .infinity, alignment: .top)
        // As encerradas não vêm no retrato: relê do banco quando o quadro muda (uma concluída sai dele).
        .task(id: Reload(demands: model.snapshot.demands, isConnected: model.isConnected)) {
            if model.isConnected { await model.loadDemands() }
        }
        .alert(renameTitle, isPresented: isPresented($renaming)) {
            TextField("Título", text: $titleDraft)
            Button("Renomear") {
                guard let target = renaming else { return }
                let title = titleDraft
                Task { await model.rename(target.id, to: title) }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text(renameMessage)
        }
        .alert(deleteTitle, isPresented: isPresented($deleting)) {
            Button(deleting?.isGeneral == true ? "Limpar" : "Excluir", role: .destructive) {
                guard let target = deleting else { return }
                Task { await model.deleteConversation(target) }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text(deleteMessage)
        }
    }

    private struct Reload: Hashable {
        let demands: [Demand]
        let isConnected: Bool
    }

    // MARK: Demandas

    @ViewBuilder
    private var demands: some View {
        let (open, closed) = model.demands(of: agent.id)
        HUDLabel(open.isEmpty ? "Demandas ativas" : "Demandas ativas (\(open.count))")
            .accessibilityAddTraits(.isHeader)
            .padding(.leading, Tokens.Space.s10)
            .padding(.top, Tokens.Space.s16)
            .padding(.bottom, Tokens.Space.s4)
        if open.isEmpty {
            Text("Nenhuma agora.")
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.textMuted)
                .padding(.horizontal, Tokens.Space.s10)
        }
        ForEach(open) { demand in demandRow(demand) }
        if !closed.isEmpty {
            sectionToggle("Encerradas", count: closed.count, spoken: "as demandas encerradas", isOpen: $showsClosed)
                .padding(.top, Tokens.Space.s8)
            if showsClosed {
                ForEach(closed) { demand in demandRow(demand) }
            }
        }
    }

    private func demandRow(_ demand: Demand) -> some View {
        let state = CompanyPresentation.demandState(demand.state)
        let owner = demand.assignee.flatMap(model.agent)?.planet
        let role = owner.map { "Responsável: \($0)" } ?? "Sem responsável"
        return Button { openDemand(demand.conversationID) } label: {
            VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                Text(demand.title)
                    .font(Tokens.Fonts.body)
                    .foregroundStyle(demand.state.isOpen ? Tokens.Colors.textSecondary : Tokens.Colors.textMuted)
                    .lineLimit(1)
                HStack(spacing: Tokens.Space.s6) {
                    Text(demand.ref).font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textMuted)
                    HUDLabel(state.text, color: state.tone.color, tracking: Tokens.Tracking.legend).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Tokens.Space.s10)
            .padding(.vertical, Tokens.Space.s6)
            .background(hovered == demand.id ? Tokens.Colors.surfaceRaised : .clear, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hovered = demand.id } else if hovered == demand.id { hovered = nil }
        }
        .orbitaTip("\(demand.title)\n\(role)")
        .accessibilityLabel("Demanda \(demand.ref), \(demand.title), \(demand.state.label.lowercased()), \(role.lowercased())")
        .accessibilityHint("Abre a conversa da demanda")
    }

    // MARK: Conversas

    /// As conversas diretas ficam recolhidas ao abrir a página: o título diz quantas são.
    @ViewBuilder
    private var conversations: some View {
        let list = model.directConversations(of: agent.id)
        if !list.isEmpty {
            sectionToggle("Conversas", count: list.count, spoken: "as conversas com \(agent.planet)", isOpen: $showsConversations)
            if showsConversations {
                ForEach(list) { summary in row(summary.conversation) }
            }
        }
    }

    /// O título que abre e recolhe uma parte da coluna; a linha inteira responde ao clique.
    private func sectionToggle(_ title: String, count: Int, spoken: String, isOpen: Binding<Bool>) -> some View {
        Button { isOpen.wrappedValue.toggle() } label: {
            HUDLabel("\(title) (\(count)) \(isOpen.wrappedValue ? "⌄" : "›")")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, Tokens.Space.s10)
                .padding(.vertical, Tokens.Space.s8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(isOpen.wrappedValue ? "Esconder" : "Mostrar") \(spoken), \(count)")
    }

    private var newButton: some View {
        let isSelected = choice == .new
        return Button { model.choose(.new, for: agent.id) } label: {
            HStack(spacing: Tokens.Space.s8) {
                Image(systemName: "plus").font(Tokens.Fonts.iconArrow)
                Text("Nova conversa").font(isSelected ? Tokens.Fonts.bodyMedium : Tokens.Fonts.body)
                Spacer(minLength: 0)
            }
            .foregroundStyle(isSelected ? Tokens.Colors.accent : Tokens.Colors.textSecondary)
            .padding(.horizontal, Tokens.Space.s10)
            .frame(height: Tokens.Size.navItem)
            .background(isSelected ? Tokens.Colors.surfaceSelected : .clear, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
            .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.control))
        }
        .buttonStyle(.plain)
        .disabled(!model.isConnected)
        .orbitaTip("Uma conversa para um assunto só. \(agent.planet) dá o título na primeira resposta")
        .accessibilityLabel("Nova conversa com \(agent.planet)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func row(_ conversation: Conversation) -> some View {
        let isSelected = choice == .conversation(conversation.id)
        let title = Self.title(of: conversation)
        return HStack(spacing: Tokens.Space.s4) {
            Button { model.choose(.conversation(conversation.id), for: agent.id) } label: {
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    Text(title)
                        .font(isSelected ? Tokens.Fonts.bodyMedium : Tokens.Fonts.body)
                        .foregroundStyle(isSelected ? Tokens.Colors.textPrimary : Tokens.Colors.textSecondary)
                        .lineLimit(1)
                    Text(conversation.isGeneral ? "Lume, WhatsApp e rotina" : CompanyPresentation.time(conversation.updatedAt))
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textMuted)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, Tokens.Space.s10)
                .padding(.vertical, Tokens.Space.s6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Na de assunto, o balão traz o título inteiro, que a coluna estreita pode cortar.
            .orbitaTip(conversation.isGeneral ? "A Geral recebe os pedidos do Lume, o WhatsApp e a rotina de \(agent.planet)" : title)
            .accessibilityLabel("Conversa \(title)\(conversation.isGeneral ? ", a geral" : "")")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityAction(named: "Renomear") { askRename(conversation) }
            .accessibilityAction(named: conversation.isGeneral ? "Limpar" : "Excluir") { deleting = conversation }
            actionsMenu(conversation)
                .padding(.trailing, Tokens.Space.s4)
                .opacity(isSelected || hovered == conversation.id ? 1 : 0)
                .allowsHitTesting(isSelected || hovered == conversation.id)
        }
        .background(isSelected ? Tokens.Colors.surfaceSelected : .clear, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
        .onHover { inside in
            if inside { hovered = conversation.id } else if hovered == conversation.id { hovered = nil }
        }
        // O botão direito traz as mesmas ações do ⋯.
        .contextMenu {
            Button("Renomear…") { askRename(conversation) }
            Button(conversation.isGeneral ? "Limpar conversa…" : "Excluir conversa…", role: .destructive) { deleting = conversation }
        }
    }

    private func actionsMenu(_ conversation: Conversation) -> some View {
        OrbitaMenu {
            OrbitaMenuEntry.item("Renomear…") { askRename(conversation) }
            OrbitaMenuEntry.item(
                conversation.isGeneral ? "Limpar conversa…" : "Excluir conversa…",
                detail: conversation.isGeneral ? "A Geral fica, vazia" : nil, tone: .danger
            ) { deleting = conversation }
        } label: { isOpen in
            Image(systemName: "ellipsis")
                .font(Tokens.Fonts.iconArrow)
                .foregroundStyle(isOpen ? Tokens.Colors.textPrimary : Tokens.Colors.textTertiary)
                .frame(width: Tokens.Size.avatarSmall, height: Tokens.Size.avatarSmall)
                .contentShape(Rectangle())
        }
        .disabled(!model.isConnected)
        .accessibilityLabel("Mais ações da conversa \(Self.title(of: conversation))")
    }

    private func askRename(_ conversation: Conversation) {
        titleDraft = conversation.title ?? ""
        renaming = conversation
    }

    /// "Geral", o título, ou "Sem título" enquanto ninguém deu um.
    static func title(of conversation: Conversation) -> String {
        conversation.title ?? (conversation.isGeneral ? "Geral" : "Sem título")
    }

    private var renameTitle: String {
        renaming.map { "Renomear “\(Self.title(of: $0))”" } ?? "Renomear"
    }

    private var renameMessage: String {
        let empty = renaming?.isGeneral == true ? "volta a se chamar Geral" : "\(agent.planet) dá um título na próxima resposta"
        return "Até \(Conversation.maxTitle) caracteres. Vazio, \(empty)."
    }

    private var deleteTitle: String {
        guard let deleting else { return "Excluir conversa" }
        return deleting.isGeneral ? "Limpar a Geral de \(agent.planet)?" : "Excluir “\(Self.title(of: deleting))”?"
    }

    private var deleteMessage: String {
        deleting?.isGeneral == true
            ? "As mensagens e as propostas sem resposta saem. Os pedidos do Lume, o WhatsApp e a rotina continuam chegando aqui."
            : "As mensagens e as propostas desta conversa saem. O que você já aprovou continua valendo."
    }

    private func isPresented(_ item: Binding<Conversation?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }
}
