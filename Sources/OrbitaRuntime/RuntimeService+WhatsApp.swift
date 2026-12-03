import Foundation
import OrbitaConnectors
import OrbitaCore
import OrbitaStore

/// WhatsApp no runtime: entrada das mensagens já filtradas, conexão, privacidade e retenção.
extension RuntimeService {
    static let privacyKey = "privacy"
    private static let unavailable = "O conector do WhatsApp não está instalado nesta cópia do Órbita."

    // MARK: Entrada

    /// Quem escuta o WhatsApp agora: agentes ativos com uma trajetória aberta vinda da fonte.
    /// "Nunca ler" de qualquer agente, ativo ou não, vale para todos.
    func refreshListeners() async {
        guard let whatsapp else { return }
        let listening = agents.filter { manifest in
            manifest.isEnabled && trajectories.contains {
                !$0.isPaused && $0.to == manifest.id && $0.from == .source(.whatsapp) && $0.carries.contains(.message)
            }
        }
        await whatsapp.configure(
            listeners: listening.map { WhatsAppSource.Listener(agent: $0.id, filters: $0.filters) },
            blocked: ListenFilter.blocked(in: agents)
        )
    }

    func blockedContacts() -> Set<ContactID> {
        ListenFilter.blocked(in: agents)
    }

    /// Última conferência antes de um agente decidir sobre uma mensagem do WhatsApp. Ela pode ter
    /// esperado na fila (ou estar sendo reprocessada) depois de o filtro mudar ou de a mensagem ser
    /// apagada: só segue se o agente ainda escuta a conversa e o remetente, e se ela ainda está guardada.
    func admits(_ event: OrbitEvent, for manifest: AgentManifest) async -> Bool {
        if case .task = event.payload {
            // A tarefa pode ter sido apagada ou concluída enquanto o evento esperava na fila
            // (uma correção, por exemplo): sem tarefa aberta não há o que organizar.
            let related = (try? await database.tasks.tasks(for: event.correlationID)) ?? []
            // Quem escreve prompt só trabalha em tarefa que exige código, e precisa saber qual é.
            if Self.writesCode(manifest) {
                guard case .task(let draft) = event.payload, draft.needsCode,
                      let task = await Self.codeTask(for: event, database: database) else { return false }
                return task.needsCode && task.status != .inProgress
            }
            return related.contains { $0.status != .done }
        }
        guard case .source(.whatsapp) = event.emitter, case .message(let message) = event.payload else { return true }
        guard ListenFilter(manifest.filters, blocked: blockedContacts()).allows(message) else { return false }
        return (try? await database.messages.holds(event.id)) ?? false
    }

    /// Sem sessão não há o que guardar: o que foi lido sai do banco, da fila agrupada e da prévia.
    func forgetMessages() async {
        do {
            try await database.messages.purgeAll()
            try await database.deliveries.discardMessages()
        } catch {
            Self.log.error("Mensagens não puderam ser apagadas: \(String(describing: type(of: error)), privacy: .public)")
        }
        previewCache.removeAll()
    }

    /// O que a fonte entrega já passou no `ListenFilter`: só isso é gravado e só os agentes
    /// que escutam a conversa recebem.
    func receive(_ event: WhatsAppSource.Event) async {
        switch event {
        case .status(let status):
            broadcast(.whatsapp(status))
        case .sessionEnded:
            // O telefone removeu o dispositivo: vale o mesmo que "Desconectar".
            await forgetMessages()
        case .message(let delivery):
            let event = OrbitEvent(emitter: .source(.whatsapp), payload: .message(delivery.message), createdAt: now())
            do {
                // `nil`: o bridge repetiu uma mensagem já gravada (reconexão). Não vira outra decisão.
                guard let stored = try await database.messages.insert(event, isMine: delivery.isMine) else { return }
                storedSinceCapCheck += 1
                if storedSinceCapCheck >= 500 {
                    storedSinceCapCheck = 0
                    try await database.messages.enforceCap()
                }
                // Mensagem minha fica só como contexto das próximas decisões.
                guard !delivery.isMine else { return }
                await bus.publish(stored, only: Set(delivery.agents))
            } catch {
                // Nunca registre o conteúdo da mensagem: só o tipo do erro.
                Self.log.error("Mensagem não pôde ser gravada: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
    }

    // MARK: Pedidos

    func respondToWhatsApp(_ request: RuntimeRequest) async throws -> RuntimeResponse {
        switch request {
        case .whatsappStatus:
            return .whatsapp(await whatsapp?.status ?? WhatsAppStatus(state: .disconnected))

        case .whatsappConnect:
            guard let whatsapp else { return .failure(message: Self.unavailable) }
            try await whatsapp.connect()
            return .whatsapp(await whatsapp.status)

        case .whatsappDisconnect:
            guard let whatsapp else { return .failure(message: Self.unavailable) }
            try await whatsapp.disconnect()
            // Desconectar leva junto o que foi lido: sessão no bridge, mensagens no banco.
            try await database.messages.purgeAll()
            try await database.deliveries.discardMessages()
            previewCache.removeAll()
            return .whatsapp(await whatsapp.status)

        case .listChats(let query):
            guard let whatsapp else { return .failure(message: Self.unavailable) }
            let text = query?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .chats(try await whatsapp.listChats(query: (text ?? "").isEmpty ? nil : text))

        case .privacy:
            return .privacy(await privacy())

        case .setPrivacy(let incoming):
            guard PrivacySettings.retentionChoices.contains(incoming.retentionDays) else {
                return .failure(message: "Prazo de retenção inválido: \(incoming.retentionDays) dias.")
            }
            if incoming.transcribeAudio, await privacy().transcribeAudio {
                // Já estava ligada: gravar o resto (a retenção) não depende de o reconhecimento estar
                // pronto agora. Se a permissão foi tirada, ela fica ligada e parada, e ninguém é perguntado.
                await whatsapp?.setTranscription(true)
            } else if incoming.transcribeAudio {
                // Só liga com o reconhecimento local pronto. Aqui o macOS pode pedir a permissão de fala;
                // sem ela nada é gravado e o motivo volta para a tela.
                let status = await whatsapp?.setTranscription(true, asking: true) ?? .missing
                guard status.state == .ready else {
                    return .failure(message: status.reason ?? "A transcrição não pôde ser ligada.")
                }
            } else {
                await whatsapp?.setTranscription(false)
            }
            let settings = PrivacySettings(retentionDays: incoming.retentionDays, transcribeAudio: incoming.transcribeAudio)
            try await database.settings.set(try OrbitaJSON.encodeString(settings), for: Self.privacyKey)
            await runRetention()
            return .privacy(settings)

        case .transcription:
            return .transcription(await whatsapp?.transcriptionStatus() ?? .missing)

        default:
            return .failure(message: "Pedido fora do WhatsApp.")
        }
    }

    func privacy() async -> PrivacySettings {
        guard let stored = try? await database.settings.value(for: Self.privacyKey),
              let settings = try? OrbitaJSON.decode(PrivacySettings.self, from: stored) else {
            return PrivacySettings()
        }
        return settings
    }

    /// Apaga as mensagens mais antigas que o prazo e confere o teto. As decisões ficam.
    func runRetention() async {
        let days = await privacy().retentionDays
        do {
            let cutoff = now().addingTimeInterval(-Double(days) * 86_400)
            try await database.messages.purge(olderThan: cutoff)
            try await database.messages.enforceCap()
            try await database.deliveries.discard(heldBefore: cutoff)
            // O consumo não tem conteúdo de ninguém: fica 30 dias, seja qual for a retenção das mensagens.
            let oldest = now().addingTimeInterval(-Double(Self.usageDays) * 86_400)
            try await database.usage.purge(before: BudgetMeter.dayKey(oldest, calendar: calendar))
        } catch {
            Self.log.error("Retenção falhou: \(String(describing: type(of: error)), privacy: .public)")
        }
    }
}
