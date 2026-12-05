import SwiftUI
import OrbitaCore
import OrbitaDesign

// MARK: Ajustes

/// As skills do skills.sh nos Ajustes: as instaladas (com o que a auditoria disse, o texto, quem
/// usa, atualizar e remover) e a busca para instalar. Tudo aqui roda o CLI no Helper, por clique:
/// nada chama o modelo.
struct SkillsCard: View {
    let model: CompanyModel

    @State private var query = ""
    @State private var listings: [SkillListing] = []
    /// O texto da última busca feita; `nil` antes da primeira.
    @State private var searched: String?
    @State private var isSearching = false
    /// O que o CLI está fazendo agora ("Instalando pdf…"); `nil` quando parado.
    @State private var busy: String?
    @State private var problem: String?
    /// A skill com o texto aberto, e o texto.
    @State private var reading: (name: String, text: String)?
    @State private var removing: SkillPack?

    private var state: SkillsState { model.skills }
    private var canRun: Bool { model.isConnected && state.unavailable == nil && busy == nil }

    var body: some View {
        FichaCard("Skills", caption: CompanyPresentation.skillsCaption) {
            if state.packs.isEmpty {
                note("Nenhuma skill instalada.")
            }
            ForEach(state.packs) { pack in
                installed(pack)
            }
            if let unavailable = state.unavailable {
                Text("◐ \(unavailable)")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.attention)
                    .fixedSize(horizontal: false, vertical: true)
            }
            search
            if let busy {
                note("◐ \(busy)")
            }
            if let problem {
                Text("✕ \(problem)")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            note(CompanyPresentation.skillsPrivacy)
        }
        .alert("Remover \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remover", role: .destructive) {
                guard let pack = removing else { return }
                run("Removendo \(pack.name)…") { await model.removeSkill(pack.name) }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text(removalMessage)
        }
    }

    private var removalMessage: String {
        guard let pack = removing else { return "" }
        let users = users(of: pack)
        return users.isEmpty
            ? "A skill sai deste Mac. Dá para instalar de novo depois."
            : "A skill sai deste Mac e da ficha de \(users.joined(separator: ", ")). Dá para instalar de novo depois."
    }

    private func users(of pack: SkillPack) -> [String] {
        model.agents.filter { $0.packs.contains(pack.name) }.map(\.planet)
    }

    /// Roda um pedido do CLI de cada vez, com o que está fazendo à vista.
    private func run(_ label: String, _ work: @escaping @MainActor () async -> String?) {
        guard busy == nil else { return }
        busy = label
        problem = nil
        Task {
            problem = await work()
            busy = nil
        }
    }

    // MARK: Instaladas

    private func installed(_ pack: SkillPack) -> some View {
        let audit = CompanyPresentation.audit(pack.audit)
        let isReading = reading?.name == pack.name
        return VStack(alignment: .leading, spacing: Tokens.Space.s6) {
            HStack(alignment: .top, spacing: Tokens.Space.s12) {
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    Text(pack.name).font(Tokens.Fonts.mono12).foregroundStyle(Tokens.Colors.textPrimary)
                    Text(CompanyPresentation.packDetail(pack))
                        .font(Tokens.Fonts.small)
                        .foregroundStyle(Tokens.Colors.textMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(CompanyPresentation.packUsers(users(of: pack)))
                        .font(Tokens.Fonts.small)
                        .foregroundStyle(Tokens.Colors.textMuted)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: Tokens.Space.s8)
                Button(isReading ? "Fechar o texto" : "Ver o texto") {
                    if isReading {
                        reading = nil
                    } else {
                        Task {
                            if let text = await model.skillText(pack.name) { reading = (pack.name, text) }
                        }
                    }
                }
                .buttonStyle(.orbita(.secondary, isCompact: true))
                .orbitaTip("O texto como entra no prompt do agente que leva esta skill.")
                .accessibilityLabel("\(isReading ? "Fechar" : "Ver") o texto da skill \(pack.name)")
                Button("Atualizar") {
                    run("Atualizando \(pack.name)…") { await model.updateSkill(pack.name) }
                }
                .buttonStyle(.orbita(.secondary, isCompact: true))
                .orbitaTip("Traz a versão mais nova do repositório. O texto dos agentes que a usam muda junto.")
                .accessibilityLabel("Atualizar a skill \(pack.name)")
                .disabled(!canRun)
                Button("Remover") { removing = pack }
                    .buttonStyle(.orbita(.secondary, isCompact: true))
                    .accessibilityLabel("Remover a skill \(pack.name)")
                    .disabled(!model.isConnected || busy != nil)
            }
            if !pack.summary.isEmpty {
                Text(pack.summary)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textSecondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(audit.text)
                .font(Tokens.Fonts.caption)
                .foregroundStyle(audit.tone.color)
                .fixedSize(horizontal: false, vertical: true)
            if isReading, let text = reading?.text {
                ScrollView {
                    Text(text)
                        .font(Tokens.Fonts.mono11)
                        .foregroundStyle(Tokens.Colors.textSecondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Tokens.Space.s10)
                }
                .frame(height: Tokens.Size.contextEditor)
                .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
                .accessibilityLabel("Texto da skill \(pack.name)")
            }
        }
        .padding(.vertical, Tokens.Space.s8)
        .padding(.horizontal, Tokens.Space.s12)
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.borderStrong, lineWidth: Tokens.Stroke.hairline))
    }

    // MARK: Busca

    private var direct: SkillListing? { CompanyPresentation.directSkill(query) }

    private var search: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s6) {
            HStack(spacing: Tokens.Space.s8) {
                SearchField(text: $query, prompt: "Buscar no skills.sh, ou dono/repo@skill", height: Tokens.Size.field)
                    .onSubmit(find)
                Button(isSearching ? "Buscando…" : "Buscar") { find() }
                    .buttonStyle(.orbita(.secondary))
                    .disabled(!canRun || isSearching || direct != nil || query.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let direct {
                listing(direct)
            } else if let searched, !isSearching, listings.isEmpty, problem == nil {
                note("Nenhuma skill para “\(searched)” no skills.sh.")
            }
            if direct == nil {
                ForEach(listings) { listing($0) }
            }
        }
        .disabled(!model.isConnected || state.unavailable != nil)
    }

    private func find() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canRun, !isSearching, direct == nil, !text.isEmpty else { return }
        isSearching = true
        problem = nil
        Task {
            let result = await model.searchSkills(text)
            listings = result.listings
            problem = result.problem
            searched = text
            isSearching = false
        }
    }

    private func listing(_ listing: SkillListing) -> some View {
        let folder = listing.name.lowercased().replacingOccurrences(of: " ", with: "-")
        let existing = state.pack(folder)
        let isInstalled = existing?.source.lowercased() == listing.source.lowercased()
        return ChatRow(name: listing.name, detail: CompanyPresentation.installs(listing)) {
            Button(isInstalled ? "Instalada" : "Instalar") {
                run("Instalando \(listing.name)…") {
                    let problem = await model.installSkill(source: listing.source, name: listing.name)
                    if problem == nil { query = "" }
                    return problem
                }
            }
            .buttonStyle(.orbita(.secondary, isCompact: true))
            .disabled(isInstalled || !canRun)
            .accessibilityLabel("\(isInstalled ? "Já instalada" : "Instalar"): \(listing.name), de \(listing.source)")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Tokens.Fonts.caption)
            .foregroundStyle(Tokens.Colors.textMuted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: Ficha

/// As skills do skills.sh na ficha do agente: uma marca por skill instalada. Vale ao Salvar.
struct PacksCard: View {
    let model: CompanyModel
    let planet: String
    @Binding var packs: [String]

    private var installed: [SkillPack] { model.skills.packs }
    private var isFull: Bool { packs.count >= Agent.maxPacks }

    var body: some View {
        FichaCard("Skills", caption: CompanyPresentation.packsCaption(planet: planet)) {
            if installed.isEmpty {
                note("Nenhuma skill instalada. Instale em Ajustes, no cartão Skills.")
            } else {
                FlowLayout(spacing: Tokens.Space.s8) {
                    ForEach(installed) { pack in
                        let isOn = packs.contains(pack.name)
                        ChoiceChip(pack.name, isSelected: isOn, showsCheck: true) {
                            if isOn {
                                packs.removeAll { $0 == pack.name }
                            } else if !isFull {
                                packs.append(pack.name)
                            }
                        }
                        .disabled(!isOn && isFull)
                        .orbitaTip(pack.summary.isEmpty ? "De \(pack.source)." : pack.summary)
                        .accessibilityLabel("Skill \(pack.name), de \(pack.source)\(isOn ? ", na ficha" : "")")
                    }
                }
            }
            // Uma skill da ficha que não está mais instalada não entra em turno nenhum.
            ForEach(packs.filter { name in !installed.contains { $0.name == name } }, id: \.self) { name in
                HStack(spacing: Tokens.Space.s8) {
                    Text("◐ “\(name)” não está mais instalada").font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.attention)
                    Button("Tirar") { packs.removeAll { $0 == name } }
                        .buttonStyle(.orbita(.secondary, isCompact: true))
                        .accessibilityLabel("Tirar a skill \(name) da ficha")
                }
            }
            if let cost = CompanyPresentation.packsCost(installed.filter { packs.contains($0.name) }) {
                note(cost)
            }
            if isFull {
                note("\(planet) já leva \(Agent.maxPacks) skills, o máximo.")
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Tokens.Fonts.caption)
            .foregroundStyle(Tokens.Colors.textMuted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: Prévias

struct SkillsViews_Previews: PreviewProvider {
    static var previews: some View {
        let model = CompanyModel(client: DemoCompanyClient())
        Group {
            SkillsCard(model: model).previewDisplayName("Ajustes · skills instaladas")
            PacksCard(model: model, planet: "Titã", packs: .constant(["revisao-de-texto"])).previewDisplayName("Ficha · skills")
            PacksCard(model: CompanyModel(client: DeadCompanyClient()), planet: "Io", packs: .constant([]))
                .previewDisplayName("Ficha · nenhuma instalada")
        }
        .padding(Tokens.Space.s24)
        .frame(width: Tokens.Size.fichaColumn)
        .background(Tokens.Colors.bg)
        .task { model.start() }
    }
}
