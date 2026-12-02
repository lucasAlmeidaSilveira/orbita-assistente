import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Modelos: os provedores de LLM e a chave de cada um. Nesta fase só a Anthropic tem adaptador.
struct ModelsScreen: View {
    @Bindable var model: ProvidersModel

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

#if DEBUG
struct ModelsScreen_Previews: PreviewProvider {
    static var previews: some View {
        ModelsScreen(model: ProvidersModel(client: DemoRuntimeClient()))
            .frame(width: 900, height: 700)
            .previewDisplayName("Modelos · sem chave")
        ModelsScreen(model: ProvidersModel(client: DemoRuntimeClient(sample: {
            var sample = DemoSystem.design
            sample.keys = [.anthropic]
            return sample
        }())))
            .frame(width: 900, height: 700)
            .previewDisplayName("Modelos · chave salva")
    }
}
#endif
