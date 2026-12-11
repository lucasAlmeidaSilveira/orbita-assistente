import Foundation
import OrbitaCore
import OrbitaStore

/// O horário em que o expediente liga sozinho, e até quando ele já foi atendido.
struct ShiftStart: Codable, Sendable, Equatable {
    /// Um horário que cabe em `Routine`: os dias e a hora.
    var cron: String
    /// Quando o horário foi marcado ou ligou o expediente pela última vez: só vale a hora que vem
    /// depois. É o que impede o Helper, ao reiniciar, de religar o que o usuário já desligou no dia.
    var since: Date

    /// A próxima hora de ligar; já passada, é a de hoje que ninguém atendeu (o Mac desligado ou
    /// dormindo). A de um dia anterior não volta: a de sexta não liga o expediente no sábado.
    func next(now: Date, calendar: Calendar) -> Date? {
        let today = calendar.startOfDay(for: now).addingTimeInterval(-1)
        // `min`: com o relógio do Mac atrasado depois de marcar, o horário não fica preso no futuro.
        return CronExpression(cron)?.next(after: max(min(since, now), today), calendar: calendar)
    }
}

/// O expediente: a chave geral do trabalho da equipe, pela mão do usuário ou pelo horário dos Ajustes.
extension Company {
    static let shiftStartKey = "company.shiftStart"

    /// Desligado, os agentes só recebem e guardam; a conversa direta e o Lume respondem do mesmo
    /// jeito. Ao ligar, quem tem pendência guardada começa a trabalhar.
    func setShift(_ isOn: Bool) async throws -> CompanyResponse {
        try await changeShift(to: isOn)
        return await shiftChanged()
    }

    private func changeShift(to isOn: Bool) async throws {
        guard isOn != shiftIsOn else { return }
        try await database.settings.set(isOn ? "1" : "0", for: Self.shiftKey)
        shiftIsOn = isOn
        if isOn { await wakeWaiting() }
    }

    private func shiftChanged() async -> CompanyResponse {
        let snapshot = await snapshot()
        broadcast(.snapshot(snapshot))
        return .snapshot(snapshot)
    }

    // MARK: Ligar sozinho

    /// Marca, troca ou tira (`nil`) o horário. A hora que já passou hoje só vale na próxima vez.
    func setShiftStart(_ cron: String?) async throws -> CompanyResponse {
        guard let cron else {
            try await database.settings.set("", for: Self.shiftStartKey)
            shiftStart = nil
            scheduleShiftStart()
            return await shiftChanged()
        }
        guard let routine = Routine(cron: cron) else { return .failure(message: "Esse horário não vale para o expediente.") }
        let start = ShiftStart(cron: routine.cron, since: now())
        try await database.settings.set(try OrbitaJSON.encodeString(start), for: Self.shiftStartKey)
        shiftStart = start
        scheduleShiftStart()
        return await shiftChanged()
    }

    func loadShiftStart() async throws {
        guard let text = try await database.settings.value(for: Self.shiftStartKey), !text.isEmpty else { return }
        shiftStart = try? OrbitaJSON.decode(ShiftStart.self, from: text)
    }

    /// Uma tarefa dorme até a hora, em trechos curtos, e refaz a conta a cada um: assim acompanha o
    /// Mac que dormiu e a mudança de relógio.
    func scheduleShiftStart() {
        shiftStartTask?.cancel()
        shiftStartTask = nil
        guard shiftStart != nil else { return }
        shiftStartTask = Task { [weak self, now, sleep] in
            while !Task.isCancelled {
                guard let next = await self?.nextShiftStart() else { return }
                let remaining = next.timeIntervalSince(now())
                guard remaining > 0 else {
                    await self?.startShift()
                    continue
                }
                do {
                    try await sleep(min(.milliseconds(Int(remaining * 1000) + 1), .seconds(15 * 60)))
                } catch { return }
            }
        }
    }

    private func nextShiftStart() -> Date? {
        shiftStart?.next(now: now(), calendar: calendar)
    }

    /// A hora chegou: liga o expediente. Já ligado, nada muda.
    private func startShift() async {
        await beginChange()
        defer { endChange() }
        // Cancelada enquanto esperava a vez: o horário mudou ou saiu.
        guard !Task.isCancelled, var start = shiftStart else { return }
        start.since = now()
        // Antes de gravar: um erro do banco não pode fazer a tarefa tentar de novo sem parar.
        shiftStart = start
        do {
            try await changeShift(to: true)
            try await database.settings.set(try OrbitaJSON.encodeString(start), for: Self.shiftStartKey)
        } catch {
            Self.log.error("O expediente não ligou no horário: \(String(describing: type(of: error)), privacy: .public)")
        }
        await broadcastSnapshot()
    }
}
