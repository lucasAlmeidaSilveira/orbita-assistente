import SwiftUI
import OrbitaCore

/// Apagar um planeta (fase 9, decisão 11): definitivo, com a confirmação do sistema e Cancelar no
/// Esc. Vale para a lista de Planetas e para o editor. O nome vai sem artigo ("Apagar Kepler?"),
/// como em "Pausar Kepler" no ⌘K: o app não sabe o gênero de um nome novo.
enum PlanetDeletion {
    static let confirm = "Apagar"
    static let cancel = "Cancelar"

    /// O botão que abre a confirmação: "Apagar Kepler…" no editor; na lista, só "Apagar…".
    static func button(_ agent: AgentManifest) -> String {
        "Apagar \(agent.planet)…"
    }

    static func title(_ agent: AgentManifest) -> String {
        "Apagar \(agent.planet)?"
    }

    /// O que sai e o que fica. Um predefinido apagado não volta: um planeta novo com o mesmo nome
    /// nasce pelo Lume, com o prompt genérico.
    static func message(_ agent: AgentManifest) -> String {
        let base = "As decisões continuam no log; as ligações saem e os pedidos em Aguardando você expiram. Não dá para desfazer."
        return agent.isNative ? "\(base) \(agent.planet) é um planeta predefinido: apagado, não volta." : base
    }
}

extension View {
    /// Mostra a confirmação enquanto `agent` tiver um planeta; "Apagar" chama `delete`.
    func confirmsPlanetDeletion(_ agent: Binding<AgentManifest?>, delete: @escaping (AgentManifest) -> Void) -> some View {
        alert(
            agent.wrappedValue.map(PlanetDeletion.title) ?? "",
            isPresented: Binding(get: { agent.wrappedValue != nil }, set: { if !$0 { agent.wrappedValue = nil } }),
            presenting: agent.wrappedValue
        ) { planet in
            Button(PlanetDeletion.confirm, role: .destructive) { delete(planet) }
            Button(PlanetDeletion.cancel, role: .cancel) {}
        } message: { planet in
            Text(PlanetDeletion.message(planet))
        }
    }
}

extension AgentManifest {
    /// Quem o editor de hoje abre: quem escuta o WhatsApp. O mesmo critério no inspetor, em
    /// Planetas e no ⌘K.
    var opensEditor: Bool {
        sources.contains { $0.source == .whatsapp }
    }
}
