import SwiftUI
import OrbitaCore
import OrbitaDesign

// Os itens do menu de modelo e do de esforço de um agente, iguais nos três lugares que os
// mostram: a linha do agente em Modelos, o cartão "Modelo" do inspetor do Sistema e o cartão
// Modelo do editor do planeta (fase 9). Quem usa decide quando vale: na hora (Modelos e
// inspetor) ou ao salvar (editor).

/// Os modelos do catálogo, com quando usar e o preço; o atual vem marcado. O aviso do acesso
/// que não está pronto ("Falta a chave da Anthropic") vai em cima.
struct ModelChoices: View {
    let current: ModelRef
    let choices: [ModelCatalog.Entry]
    let warning: String?
    let select: (ModelRef) -> Void

    var body: some View {
        if let warning {
            Text(warning)
            Divider()
        }
        ForEach(choices, id: \.model) { entry in
            Toggle(isOn: Binding(
                get: { current.isSameModel(as: entry.model) },
                set: { isOn in if isOn { select(entry.model) } }
            )) {
                Text(Self.title(entry))
            }
        }
    }

    /// "Claude Haiku · rápido e barato, para quem roda a cada mensagem · US$ 0,10 / 0,50".
    static func title(_ entry: ModelCatalog.Entry) -> String {
        "\(entry.model.displayName) · \(entry.note) · \(UsagePresentation.price(entry.price))"
    }
}

/// Quanto o modelo raciocina antes de decidir: o padrão do agente ou um nível escolhido.
struct EffortChoices: View {
    let agent: AgentManifest
    let select: (Effort?) -> Void

    var body: some View {
        Toggle(isOn: binding(nil)) {
            Text("Padrão deste agente (\(agent.defaultEffort.displayName.lowercased()))")
        }
        Divider()
        ForEach(Effort.allCases, id: \.self) { level in
            Toggle(isOn: binding(level)) { Text("\(level.displayName) · \(level.hint)") }
        }
    }

    private func binding(_ level: Effort?) -> Binding<Bool> {
        Binding(
            get: { agent.model.effort == level },
            set: { isOn in if isOn { select(level) } }
        )
    }
}

extension Array where Element == ProviderStatus {
    /// O provedor tem adaptador nesta versão. Antes de o Helper dizer, conta que tem.
    func isAvailable(_ provider: ProviderID) -> Bool {
        first { $0.provider == provider }?.isAvailable ?? true
    }

    /// Os modelos do catálogo cujo provedor tem adaptador: os do menu de modelo.
    var modelChoices: [ModelCatalog.Entry] {
        ModelCatalog.entries.filter { isAvailable($0.model.provider) }
    }

    /// "Falta a chave da Anthropic" ou "O Claude Code não está pronto": o acesso escolhido para o
    /// provedor não está pronto. `nil` pronto, ou antes de o Helper dizer.
    func accessWarning(for provider: ProviderID) -> String? {
        first { $0.provider == provider }?.accessWarning
    }
}

extension AgentManifest {
    /// "Esforço médio": o que vale agora, escolhido ou o padrão.
    var effortLine: String {
        "Esforço \(effectiveEffort.displayName.lowercased())"
    }

    /// O que o VoiceOver diz do esforço: "Médio, o padrão" quando não foi escolhido.
    var spokenEffort: String {
        model.effort == nil ? "\(effectiveEffort.displayName), o padrão" : effectiveEffort.displayName
    }
}
