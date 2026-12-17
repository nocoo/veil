import Foundation

public struct TranslationJobCallbacks: Sendable {
    public let onPartial: @Sendable (UUID, String) -> Void
    public let onComplete: @Sendable (UUID, String) -> Void
    public let onError: @Sendable (UUID, String) -> Void

    public init(
        onPartial: @escaping @Sendable (UUID, String) -> Void,
        onComplete: @escaping @Sendable (UUID, String) -> Void,
        onError: @escaping @Sendable (UUID, String) -> Void
    ) {
        self.onPartial = onPartial
        self.onComplete = onComplete
        self.onError = onError
    }
}

public actor TranslationQueue {
    private struct Job {
        let entryID: UUID
        let sourceText: String
        let targetLanguage: TargetLanguage
        let recentContext: [String]
        let config: TranslationConfig
        let generation: UInt64
        let callbacks: TranslationJobCallbacks
    }

    private let client: TranslationClientProtocol
    private let maxConcurrency: Int
    private var generation: UInt64 = 0
    private var pending: [Job] = []
    private var runningTasks: [UUID: Task<Void, Never>] = [:]

    public init(client: TranslationClientProtocol, maxConcurrency: Int = 3) {
        self.client = client
        self.maxConcurrency = max(1, maxConcurrency)
    }

    public func currentGeneration() -> UInt64 {
        generation
    }

    public func enqueue(
        entryID: UUID,
        sourceText: String,
        targetLanguage: TargetLanguage,
        recentContext: [String],
        config: TranslationConfig,
        callbacks: TranslationJobCallbacks
    ) {
        let job = Job(
            entryID: entryID,
            sourceText: sourceText,
            targetLanguage: targetLanguage,
            recentContext: recentContext,
            config: config,
            generation: generation,
            callbacks: callbacks
        )
        if let idx = pending.firstIndex(where: { $0.entryID == entryID }) {
            pending[idx] = job
        } else {
            pending.append(job)
        }
        pump()
    }

    public func cancelAll() {
        generation &+= 1
        pending.removeAll()
        for task in runningTasks.values {
            task.cancel()
        }
        runningTasks.removeAll()
    }

    private func pump() {
        while runningTasks.count < maxConcurrency, !pending.isEmpty {
            let job = pending.removeFirst()
            guard job.generation == generation else { continue }

            let task = Task { [client] in
                await self.execute(job: job, client: client)
            }
            runningTasks[job.entryID] = task
        }
    }

    private func execute(job: Job, client: TranslationClientProtocol) async {
        defer {
            runningTasks.removeValue(forKey: job.entryID)
            pump()
        }

        do {
            let result = try await client.translateStream(
                text: job.sourceText,
                targetLanguage: job.targetLanguage,
                recentContext: job.recentContext,
                config: job.config
            ) { [weak self] partial in
                Task { [weak self] in
                    guard let self else { return }
                    if await self.isCurrent(generation: job.generation) {
                        job.callbacks.onPartial(job.entryID, partial)
                    }
                }
            }
            guard !Task.isCancelled, job.generation == generation else { return }
            job.callbacks.onComplete(job.entryID, result)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, job.generation == generation else { return }
            job.callbacks.onError(job.entryID, error.localizedDescription)
        }
    }

    private func isCurrent(generation candidate: UInt64) -> Bool {
        candidate == generation
    }
}
