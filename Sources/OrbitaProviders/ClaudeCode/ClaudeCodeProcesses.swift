import Darwin
import Dispatch
import Foundation
import OrbitaCore

/// Como um processo `claude` terminou.
struct ClaudeCodeExit: Sendable, Equatable {
    enum Status: Sendable, Equatable {
        case exited(Int32)
        case signaled(Int32)
    }

    var status: Status
    var stdout: Data
    /// A saída de erro disse "unknown option": a versão instalada não conhece um dos argumentos
    /// fixos. A saída de erro em si não sai daqui (pode repetir o pedido): só esta marca.
    var rejectedOption: Bool = false
}

/// Por que uma execução não chegou ao fim normal. Cancelar devolve `CancellationError`.
enum ClaudeCodeRunFailure: Error, Equatable {
    /// O `posix_spawn` recusou, com o código do erro: o executável sumiu, não roda…
    case launch(Int32)
    /// Passou do prazo e foi encerrado.
    case timedOut
    /// A saída padrão passou do limite e o processo foi encerrado.
    case outputTooLarge
}

/// Sobe e acompanha os processos `claude` de um provedor (fase 8).
///
/// Cada um nasce por `posix_spawn`, sem grupo de processos novo: fica no grupo do Helper, que o
/// launchd encerra inteiro se o Helper morrer. O `Process` da Foundation põe o filho num grupo
/// próprio, que sobreviveria (medido na etapa 3). O filho recebe só a entrada, a saída e a saída de
/// erro, com todos os sinais no padrão: o Helper ignora o SIGTERM para tratá-lo, e o filho herdaria
/// isso. Encerrar é sempre pelo PID, e só enquanto o processo não foi recolhido. Nenhuma thread fica
/// presa esperando: a saída chega pelo `DispatchIO` e o fim do processo, pelo kqueue.
final class ClaudeCodeProcesses: @unchecked Sendable {
    /// Mais que isso na saída padrão é um `claude` com defeito: ele é encerrado.
    static let outputLimit = 10 * 1024 * 1024

    let outputLimit: Int
    /// Depois do SIGTERM, quanto o processo tem antes do SIGKILL.
    let terminateGrace: TimeInterval
    /// Os testes anotam aqui o PID de cada processo que sobe.
    private let didSpawn: @Sendable (pid_t) -> Void
    private let lock = NSLock()
    private var running: [pid_t: ClaudeCodeExecution] = [:]
    private var isShutDown = false

    init(
        outputLimit: Int = ClaudeCodeProcesses.outputLimit, terminateGrace: TimeInterval = ClaudeCodeTimeouts.terminateGrace,
        didSpawn: @escaping @Sendable (pid_t) -> Void = { _ in }
    ) {
        self.outputLimit = outputLimit
        self.terminateGrace = terminateGrace
        self.didSpawn = didSpawn
    }

    /// Os que ainda não terminaram.
    var runningPIDs: [pid_t] {
        lock.withLock { Array(running.keys) }
    }

    /// Roda até o processo sair e a saída fechar. Cancelar a tarefa, passar do prazo ou da saída
    /// máxima encerra o processo, e só então a chamada volta: quando ela volta, o processo já saiu.
    /// `outputLimit` troca o limite da saída só nesta execução (a do planeta com ferramentas é maior).
    func run(_ invocation: ClaudeCodeInvocation, timeout: TimeInterval, outputLimit: Int? = nil) async throws -> ClaudeCodeExit {
        try Task.checkCancellation()
        let limit = outputLimit ?? self.outputLimit
        // Subir e registrar sob a mesma trava: depois de `shutdown`, nenhum processo novo passa.
        let execution = try lock.withLock { () throws -> ClaudeCodeExecution in
            guard !isShutDown else { throw CancellationError() }
            let execution = ClaudeCodeExecution(try Self.spawn(invocation), outputLimit: limit, grace: terminateGrace)
            running[execution.pid] = execution
            return execution
        }
        didSpawn(execution.pid)
        defer { lock.withLock { running[execution.pid] = nil } }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                execution.start(input: invocation.input, timeout: timeout, continuation: continuation)
            }
        } onCancel: {
            execution.halt(.cancelled)
        }
    }

    /// O Helper está parando: encerra os que rodam, espera eles saírem (até o SIGKILL) e não sobe
    /// mais nenhum.
    func shutdown() async {
        let executions = lock.withLock { () -> [ClaudeCodeExecution] in
            isShutDown = true
            return Array(running.values)
        }
        executions.forEach { $0.halt(.cancelled) }
        let deadline = ContinuousClock.now + .seconds(terminateGrace + 1)
        while lock.withLock({ !running.isEmpty }), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: Subir o processo

    struct Spawned: Sendable {
        let pid: pid_t
        let input: Int32
        let output: Int32
        let errors: Int32
    }

    private static func spawn(_ invocation: ClaudeCodeInvocation) throws -> Spawned {
        var input: [Int32] = [-1, -1]
        var output: [Int32] = [-1, -1]
        var errors: [Int32] = [-1, -1]
        guard pipe(&input) == 0, pipe(&output) == 0, pipe(&errors) == 0 else {
            let failure = errno
            (input + output + errors).filter { $0 >= 0 }.forEach { close($0) }
            throw ClaudeCodeRunFailure.launch(failure)
        }
        // Nenhuma ponta vaza para outro filho que o Helper suba ao mesmo tempo (no filho, o `dup2`
        // abaixo cria a entrada e as saídas sem essa marca), e escrever num `claude` que já saiu
        // devolve erro em vez de derrubar o Helper com SIGPIPE.
        for descriptor in input + output + errors { _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC) }
        _ = fcntl(input[1], F_SETNOSIGPIPE, 1)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, input[0], 0)
        posix_spawn_file_actions_adddup2(&actions, output[1], 1)
        posix_spawn_file_actions_adddup2(&actions, errors[1], 2)
        posix_spawn_file_actions_addchdir_np(&actions, invocation.workingDirectory.path)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        var allSignals = sigset_t()
        sigfillset(&allSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        posix_spawnattr_setsigdefault(&attributes, &allSignals)
        // Sem POSIX_SPAWN_SETPGROUP: o filho fica no grupo do Helper. CLOEXEC_DEFAULT: só a entrada,
        // a saída e a saída de erro passam para o filho.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))

        let path = invocation.executable.path
        let arguments = [path] + invocation.arguments
        let environment = invocation.environment.map { "\($0.key)=\($0.value)" }.sorted()
        var pid = pid_t()
        let status = withCStrings(arguments) { argv in
            withCStrings(environment) { envp in
                posix_spawn(&pid, path, &actions, &attributes, argv, envp)
            }
        }
        close(input[0])
        close(output[1])
        close(errors[1])
        guard status == 0 else {
            close(input[1])
            close(output[0])
            close(errors[0])
            throw ClaudeCodeRunFailure.launch(status)
        }
        return Spawned(pid: pid, input: input[1], output: output[0], errors: errors[0])
    }

    private static func withCStrings<Result>(
        _ strings: [String], _ body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) -> Result
    ) -> Result {
        let pointers = strings.map { strdup($0) } + [nil]
        defer { pointers.forEach { free($0) } }
        return pointers.withUnsafeBufferPointer { body($0.baseAddress!) }
    }
}

/// Uma execução: junta a saída, o fim do processo e o motivo de ter parado, e responde uma vez só,
/// quando o processo saiu e as duas saídas fecharam (a de erro diz se um argumento foi recusado).
private final class ClaudeCodeExecution: @unchecked Sendable {
    enum Stop {
        case cancelled, timedOut, overflow
    }

    /// Da saída de erro, só o começo fica em memória, para reconhecer "unknown option".
    private static let errorSampleLimit = 4 * 1024
    /// Depois de o processo sair, quanto ainda esperar as saídas fecharem: um neto que as herdou pode
    /// segurá-las abertas.
    private static let drainGrace: TimeInterval = 2

    let pid: pid_t
    private let spawned: ClaudeCodeProcesses.Spawned
    private let outputLimit: Int
    private let grace: TimeInterval
    private let queue = DispatchQueue(label: "dev.orbita.claude-code.processo")
    private let lock = NSLock()
    /// Saiu (ainda zumbi, com o PID reservado, ou já recolhido): nenhum sinal sai daqui em diante.
    private var hasExited = false
    private var status: ClaudeCodeExit.Status?
    private var stop: Stop?
    private var killer: DispatchWorkItem?
    private var deadline: DispatchWorkItem?
    private var output = Data()
    private var overflowed = false
    private var errorSample = Data()
    private var outputClosed = false
    private var errorsClosed = false
    private var channels: [DispatchIO] = []
    private var exitSource: (any DispatchSourceProcess)?
    private var continuation: CheckedContinuation<ClaudeCodeExit, any Error>?

    init(_ spawned: ClaudeCodeProcesses.Spawned, outputLimit: Int, grace: TimeInterval) {
        self.spawned = spawned
        self.outputLimit = outputLimit
        self.grace = grace
        pid = spawned.pid
    }

    func start(input: Data, timeout: TimeInterval, continuation: CheckedContinuation<ClaudeCodeExit, any Error>) {
        lock.withLock { self.continuation = continuation }
        writeInput(input)
        read(spawned.output, isOutput: true)
        read(spawned.errors, isOutput: false)
        let item = DispatchWorkItem { [self] in halt(.timedOut) }
        lock.withLock { deadline = item }
        queue.asyncAfter(deadline: .now() + timeout, execute: item)
        waitForExit()
    }

    /// Para por um motivo (o primeiro vale): SIGTERM agora e, se o processo não sair em `grace`
    /// segundos, SIGKILL.
    func halt(_ reason: Stop) {
        lock.withLock {
            if stop == nil { stop = reason }
            guard !hasExited else { return }
            kill(pid, SIGTERM)
            guard killer == nil else { return }
            let item = DispatchWorkItem { [weak self] in self?.forceKill() }
            killer = item
            queue.asyncAfter(deadline: .now() + grace, execute: item)
        }
    }

    private func forceKill() {
        lock.withLock {
            if !hasExited { _ = kill(pid, SIGKILL) }
        }
    }

    /// O pedido vai inteiro e a entrada fecha: o `claude -p` lê até o fim dela.
    private func writeInput(_ input: Data) {
        let descriptor = spawned.input
        let data = input.withUnsafeBytes { DispatchData(bytes: $0) }
        DispatchIO.write(toFileDescriptor: descriptor, data: data, runningHandlerOn: queue) { _, _ in
            close(descriptor)
        }
    }

    /// Lê até o fim. A saída padrão é guardada até o limite; da de erro, só o começo.
    private func read(_ descriptor: Int32, isOutput: Bool) {
        let channel = DispatchIO(type: .stream, fileDescriptor: descriptor, queue: queue) { _ in close(descriptor) }
        channel.setLimit(lowWater: 1)
        lock.withLock { channels.append(channel) }
        channel.read(offset: 0, length: Int.max, queue: queue) { [self] done, data, _ in
            if let data, !data.isEmpty {
                if isOutput { append(data, from: channel) } else { sample(data) }
            }
            guard done else { return }
            channel.close()
            didClose(isOutput: isOutput)
        }
    }

    private func append(_ data: DispatchData, from channel: DispatchIO) {
        let overflow = lock.withLock { () -> Bool in
            guard !overflowed else { return false }
            data.enumerateBytes { bytes, _, _ in output.append(bytes) }
            guard output.count > outputLimit else { return false }
            overflowed = true
            output = Data()
            return true
        }
        if overflow {
            halt(.overflow)
            channel.close(flags: .stop)
        }
    }

    private func sample(_ data: DispatchData) {
        lock.withLock {
            guard errorSample.count < Self.errorSampleLimit else { return }
            data.enumerateBytes { bytes, _, stop in
                errorSample.append(contentsOf: bytes.prefix(Self.errorSampleLimit - errorSample.count))
                stop = errorSample.count >= Self.errorSampleLimit
            }
        }
    }

    private func didClose(isOutput: Bool) {
        lock.withLock {
            if isOutput { outputClosed = true } else { errorsClosed = true }
        }
        finishIfReady()
    }

    /// Espera o fim pelo kqueue, sem prender thread nenhuma: o aviso chega quando o processo sai (ou
    /// na hora, se ele já tinha saído). Nesse momento ele ainda é zumbi, com o PID reservado: os
    /// sinais param aqui, antes de ele ser recolhido, e nenhum acerta outro processo com o mesmo PID.
    private func waitForExit() {
        let pid = pid
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        source.setEventHandler { [self] in
            source.cancel()
            lock.withLock {
                hasExited = true
                killer?.cancel()
                deadline?.cancel()
                exitSource = nil
            }
            var raw: Int32 = 0
            while waitpid(pid, &raw, 0) == -1, errno == EINTR {}
            processDidExit(Self.status(raw))
        }
        lock.withLock { exitSource = source }
        source.activate()
    }

    private static func status(_ raw: Int32) -> ClaudeCodeExit.Status {
        let signal = raw & 0x7f
        return signal == 0 ? .exited((raw >> 8) & 0xff) : .signaled(signal)
    }

    private func processDidExit(_ status: ClaudeCodeExit.Status) {
        let channels = lock.withLock { () -> [DispatchIO] in
            self.status = status
            return self.channels
        }
        queue.asyncAfter(deadline: .now() + Self.drainGrace) {
            channels.forEach { $0.close(flags: .stop) }
        }
        finishIfReady()
    }

    private func finishIfReady() {
        let ready = lock.withLock { () -> (CheckedContinuation<ClaudeCodeExit, any Error>, Result<ClaudeCodeExit, any Error>)? in
            guard outputClosed, errorsClosed, let status, let continuation else { return nil }
            self.continuation = nil
            let result: Result<ClaudeCodeExit, any Error> = switch stop {
            case .cancelled: .failure(CancellationError())
            case .timedOut: .failure(ClaudeCodeRunFailure.timedOut)
            case .overflow: .failure(ClaudeCodeRunFailure.outputTooLarge)
            case nil: .success(ClaudeCodeExit(
                status: status, stdout: output,
                rejectedOption: String(decoding: errorSample, as: UTF8.self).contains("unknown option")
            ))
            }
            return (continuation, result)
        }
        if let (continuation, result) = ready { continuation.resume(with: result) }
    }
}
