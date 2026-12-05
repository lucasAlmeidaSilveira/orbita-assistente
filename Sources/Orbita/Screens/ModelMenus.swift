import SwiftUI
import OrbitaCore
import OrbitaDesign

// Os itens do menu de modelo e do de esforço de um agente, iguais nos três lugares que os
// mostram: a linha do agente em Modelos, o cartão "Modelo" do inspetor do Sistema e o cartão
// Modelo do editor do planeta (fase 9). Quem usa decide quando vale: na hora (Modelos e
// inspetor) ou ao salvar (editor).

/// Os modelos do catálogo no menu: o nome, quando usar embaixo e o preço por milhão à direita;
/// o atual vem marcado. O aviso do acesso que não está pronto ("◐ Falta a chave da Anthropic")
/// vai em cima, em âmbar, antes do título da seção quando há um ("MODELO", no menu que junta o
/// modelo e o esforço).
enum ModelChoices {
    static func entries(
        current: ModelRef, choices: [ModelCatalog.Entry], warning: String?, header: String? = nil,
        select: @escaping @MainActor (ModelRef) -> Void
    ) -> [OrbitaMenuEntry] {
        var entries: [OrbitaMenuEntry] = []
        if let warning {
            entries.append(.note("◐ \(warning)", tone: .attention))
        }
        if let header {
            entries.append(.header(header))
        } else if warning != nil {
            entries.append(.divider)
        }
        entries += choices.map { entry in
            .item(
                entry.model.displayName, detail: entry.note, trailing: UsagePresentation.price(entry.price),
                isChecked: current.isSameModel(as: entry.model)
            ) { select(entry.model) }
        }
        return entries
    }
}

/// Quanto o modelo raciocina antes de decidir: o padrão do agente ou um nível escolhido.
enum EffortChoices {
    static func entries(agent: AgentManifest, select: @escaping @MainActor (Effort?) -> Void) -> [OrbitaMenuEntry] {
        var entries: [OrbitaMenuEntry] = [
            .item(
                "Padrão deste agente", trailing: agent.defaultEffort.displayName.lowercased(),
                isChecked: agent.model.effort == nil
            ) { select(nil) },
            .divider,
        ]
        entries += Effort.allCases.map { level in
            .item(level.displayName, detail: level.hint, isChecked: agent.model.effort == level) { select(level) }
        }
        return entries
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
