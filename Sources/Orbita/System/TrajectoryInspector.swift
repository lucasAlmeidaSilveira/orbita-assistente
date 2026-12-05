import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Inspetor da ligação selecionada no Sistema (o painel da direita de `Fluxo.dc.html`): origem →
/// destino, o que viaja, condição, entrega, o que passou hoje, pausar e remover. Aberto, ele mantém
/// a atividade do dia em dia (`TrajectoryModel.run`); fechado, nada roda.
struct TrajectoryInspector: View {
    let model: TrajectoryModel
    let trajectory: Trajectory
    /// O Enter do grafo põe o foco em "Entrega", o primeiro controle que o teclado alcança.
    let focus: FocusState<SystemFocus?>.Binding

    private var destination: AgentManifest? { model.agent(trajectory.to) }

    private var isBatched: Bool {
        if case .batched = trajectory.delivery { return true }
        return false
    }

    /// A fonte Claude Code publica a cada leitura: a ligação dela só aceita as frases de limiar.
    private var onlyPresets: Bool { trajectory.from == .source(.claudeCode) }

    private var presets: [String] {
        if onlyPresets { return ConditionPreset.presets(for: .metric).map(\.rawValue) }
        return PayloadKind.allCases.filter(trajectory.carries.contains).flatMap(\.conditionPresets)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s18) {
            TrajectoryHeader(
                origin: end(trajectory.from), destination: end(.agent(trajectory.to)),
                sentence: TrajectoryText.sentence(
                    from: model.name(of: trajectory.from), to: destination,
                    destinationName: model.name(of: .agent(trajectory.to)), kinds: trajectory.carries
                )
            )
            if let notice = model.notice {
                Text(notice)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            PayloadSection(kinds: trajectory.carries)
            ConditionPicker(presets: presets, condition: trajectory.condition?.text, onlyPresets: onlyPresets) { text in
                Task { await model.setCondition(trajectory.id, text) }
            }
            .id(trajectory.id)
            // A tela muda depois do ok: até lá, outra mudança sairia da lista velha.
            .disabled(model.isSending || model.system.connection != .connected)
            DeliveryPicker(isBatched: Binding(
                get: { isBatched },
                set: { value in Task { await model.setBatched(trajectory.id, value) } }
            )) { control in
                control.focused(focus, equals: .inspector)
            }
            // Este não desliga durante o envio: desligado, perderia o foco do teclado de quem
            // acabou de confirmar com Espaço. O modelo já recusa a segunda mudança até a primeira voltar.
            .disabled(model.system.connection != .connected)
            ScrollView {
                PassageList(passages: model.passages, pending: model.pendingLine(for: trajectory.id))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)
            Spacer(minLength: 0)
            HStack(spacing: Tokens.Space.s8) {
                Button(trajectory.isPaused ? "Retomar" : "Pausar trajetória") {
                    Task { await model.setPaused(trajectory.id, !trajectory.isPaused) }
                }
                .buttonStyle(.orbita(.secondary, fillsWidth: true))
                Button("Remover") {
                    Task { await model.remove(trajectory.id) }
                }
                .buttonStyle(.orbita(.danger, fillsWidth: true))
                .orbitaTip("Some na hora; o Desfazer fica 30 s no alto do Sistema")
            }
            .disabled(model.isSending || model.system.connection != .connected)
        }
        .padding(Tokens.Space.s20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Inspetor da trajetória")
        // Esc devolve o foco ao grafo.
        .onExitCommand { focus.wrappedValue = .graph }
        .task { await model.run() }
    }

    private func end(_ emitter: EmitterID) -> TrajectoryHeader.End {
        switch emitter {
        case .source(let source):
            return .source(source)
        case .agent(let id):
            let agent = model.agent(id)
            return .agent(name: agent?.planet ?? id.rawValue, orbit: agent?.orbit ?? .comunicacao, status: model.system.status(of: id))
        case .lume, .user:
            return .source(.whatsapp)
        }
    }
}
