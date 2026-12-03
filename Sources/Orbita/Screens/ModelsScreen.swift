import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Modelos: os provedores de LLM e a chave de cada um, e o modelo de cada agente (fase 5,
/// decisão 16). Nesta fase só a Anthropic tem adaptador.
struct ModelsScreen: View {
    @Bindable var model: ProvidersModel
    let system: SystemModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Space.s24) {
                VStack(alignment: .leading, spacing: Tokens.Space.s8) {
                    Text("Modelos")
                        .font(Tokens.Fonts.display())
                        .accessibilityAddTraits(.isHeader)
                    Text("Os agentes chamam os modelos pelo Helper. A chave de API fica só no Keychain do seu Mac: depois de salva, nem esta tela consegue ler de volta.")
                        .font(Tokens.Fonts.body)
                        .lineSpacing(Tokens.Space.s3)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if model.providers.isEmpty {
                    Text(model.message ?? "Carregando os provedores…")
                        .font(Tokens.Fonts.body)
                        .foregroundStyle(model.failed ? Tokens.Colors.danger : Tokens.Colors.textMuted)
                }

                ForEach(model.providers) { provider in
                    ProviderCard(model: model, provider: provider)
                }

                AgentModelSection(system: system, providers: model.providers)
            }
            .padding(Tokens.Space.s32)
            .frame(maxWidth: Tokens.Size.readingColumn, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Tokens.Colors.bg)
        .task { await model.load() }
    }
}

private struct ProviderCard: View {
    @Bindable var model: ProvidersModel
    let provider: ProviderStatus

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s12) {
            HStack(alignment: .firstTextBaseline) {
                Text(provider.provider.screenName).font(Tokens.Fonts.title())
                Spacer()
                HUDLabel(stateText, color: stateColor, tracking: Tokens.Tracking.legend)
            }

            if provider.isAvailable {
                HStack(spacing: Tokens.Space.s8) {
                    SecureField("Chave de API", text: $model.draftKey, prompt: Text(provider.hasKey ? "Cole uma chave nova para trocar" : "Cole a chave de API"))
                        .textFieldStyle(.plain)
                        .font(Tokens.Fonts.body)
                        .padding(.horizontal, Tokens.Space.s12)
                        .frame(height: Tokens.Size.button)
                        .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
                        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
                        .onSubmit { save() }
                    Button("Salvar chave") { save() }
                        .buttonStyle(.orbita(.primary))
                        .disabled(!model.canSave)
                    if provider.hasKey {
                        Button("Remover") {
                            Task { await model.removeKey(for: provider.provider) }
                        }
                        .buttonStyle(.orbita(.danger))
                        .disabled(model.isSaving)
                    }
                }
                if let message = model.message {
                    Text(message)
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(model.failed ? Tokens.Colors.danger : Tokens.Colors.orbitMaquina)
                }
            } else {
                Text("Chega numa próxima fase.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
            }
        }
        .padding(Tokens.Space.s16)
        .background(Tokens.Colors.surface, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.borderSubtle, lineWidth: Tokens.Stroke.hairline))
    }

    private func save() {
        Task { await model.saveKey(for: provider.provider) }
    }

    private var stateText: String {
        if !provider.isAvailable { return "○ Indisponível" }
        return provider.hasKey ? "● Chave no Keychain" : "◐ Sem chave"
    }

    private var stateColor: Color {
        if !provider.isAvailable { return Tokens.Colors.textMuted }
        return provider.hasKey ? Tokens.Colors.orbitMaquina : Tokens.Colors.attention
    }
}

/// "Modelo de cada agente": esfera, nome, função e o menu com os modelos que têm adaptador.
private struct AgentModelSection: View {
    let system: SystemModel
    let providers: [ProviderStatus]

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s12) {
            VStack(alignment: .leading, spacing: Tokens.Space.s4) {
                Text("Modelo de cada agente")
                    .font(Tokens.Fonts.title())
                    .accessibilityAddTraits(.isHeader)
                Text("A troca vale a partir da próxima mensagem; o que já está rodando termina com o modelo de antes.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if system.agents.isEmpty {
                Text(system.connection == .connected ? "Nenhum agente em órbita ainda." : "Conectando ao Helper…")
                    .font(Tokens.Fonts.body)
                    .foregroundStyle(Tokens.Colors.textMuted)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(system.agents.enumerated()), id: \.element.id) { index, agent in
                        AgentModelRow(system: system, agent: agent, providers: providers)
                            .overlay(alignment: .top) {
                                if index > 0 { Rectangle().fill(Tokens.Colors.rowDivider).frame(height: Tokens.Stroke.hairline) }
                            }
                    }
                }
                .padding(.horizontal, Tokens.Space.s16)
                .background(Tokens.Colors.surface, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
                .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.borderSubtle, lineWidth: Tokens.Stroke.hairline))
            }
            if let notice = system.notice {
                Text(notice)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct AgentModelRow: View {
    let system: SystemModel
    let agent: AgentManifest
    let providers: [ProviderStatus]

    /// Só os modelos do catálogo cujo provedor tem adaptador nesta versão.
    private var choices: [ModelCatalog.Entry] {
        ModelCatalog.entries.filter { system.isProviderAvailable($0.model.provider) }
    }

    /// "Falta a chave da Anthropic", quando o provedor do modelo atual está sem chave.
    private var warning: String? {
        guard let status = providers.first(where: { $0.provider == agent.model.provider }), !status.hasKey else { return nil }
        return agent.model.provider.missingKeyText
    }

    var body: some View {
        HStack(spacing: Tokens.Space.s12) {
            PlanetSphere(orbit: agent.orbit, status: system.status(of: agent.id).withoutFlare, size: Tokens.Size.flowSphere)
            VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                Text(agent.planet).font(Tokens.Fonts.bodySemibold).foregroundStyle(Tokens.Colors.textPrimary)
                // Função e estado em texto: a esfera sozinha só diria o estado pela cor.
                StateLabel(manifest: agent, status: system.status(of: agent.id))
            }
            Spacer(minLength: Tokens.Space.s12)
            Menu {
                if let warning {
                    Text(warning)
                    Divider()
                }
                ForEach(choices, id: \.model) { entry in
                    Toggle(isOn: Binding(
                        get: { agent.model.isSameModel(as: entry.model) },
                        set: { isOn in if isOn { Task { await system.setModel(agent.id, entry.model) } } }
                    )) {
                        Text("\(entry.model.displayName) · \(entry.note)")
                    }
                }
            } label: {
                MenuLabel(title: agent.model.displayName)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(system.busy.contains(agent.id) || system.connection != .connected)
            .accessibilityLabel("Modelo de \(agent.planet)")
            .accessibilityValue(warning.map { "\(agent.model.displayName), \($0.lowercased())" } ?? agent.model.displayName)
        }
        .padding(.vertical, Tokens.Space.s12)
    }
}

#if DEBUG
struct ModelsScreen_Previews: PreviewProvider {
    @MainActor
    private static func screen(keys: Set<ProviderID>) -> some View {
        var sample = DemoSystem.design
        sample.keys = keys
        let client = DemoRuntimeClient(sample: sample)
        let system = SystemModel(client: client)
        system.start()
        return ModelsScreen(model: ProvidersModel(client: client), system: system)
            .frame(width: 900, height: 760)
    }

    static var previews: some View {
        screen(keys: []).previewDisplayName("Modelos · sem chave")
        screen(keys: [.anthropic]).previewDisplayName("Modelos · chave salva")
    }
}
#endif
