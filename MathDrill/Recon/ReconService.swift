import Foundation
import SwiftData
import UIKit

/// Runs one recon job: OCR-model calls per page (at most `concurrency` at once), each result checkpointed to disk
/// the moment it arrives, plus the review-time edits (HTML, retries, figure crops).
@MainActor
@Observable
final class ReconSession {
    static let concurrency = 3
    static let maxTokens = 12000

    enum ReconError: LocalizedError {
        case emptyReply

        var errorDescription: String? {
            switch self {
            case .emptyReply: return "모델이 HTML을 돌려주지 않았습니다."
            }
        }
    }

    private(set) var job: ReconJob
    private(set) var isRunning = false
    private(set) var runningPageIDs: Set<UUID> = []
    var saveError: String?

    private let context: ModelContext
    private var runTask: Task<Void, Never>?
    private var retryTasks: [UUID: Task<Void, Never>] = [:]
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    init(job: ReconJob, context: ModelContext) {
        var job = job
        job.resetInterruptedPages()
        self.job = job
        self.context = context
    }

    var finishedCount: Int { job.pages.filter { $0.status == .done }.count }
    var pendingCount: Int { job.pages.filter { $0.status == .pending }.count }
    var failedCount: Int { job.pages.filter { $0.status == .failed }.count }

    func page(_ id: UUID) -> ReconPage? {
        job.pages.first { $0.id == id }
    }

    func source(for page: ReconPage) -> ReconSource? {
        job.source(for: page)
    }

    // MARK: - Running

    /// Starts every pending page. The caller has already confirmed the call count with the student.
    func runPending() {
        guard !isRunning else { return }
        let ids = job.pages.filter { $0.status == .pending }.map(\.id)
        guard !ids.isEmpty else { return }
        job.started = true
        persist()
        isRunning = true
        beginBackgroundWindow()
        runTask = Task { [weak self] in
            await withTaskGroup(of: Void.self) { group in
                var queue = ids.makeIterator()
                for _ in 0..<Self.concurrency {
                    guard let id = queue.next() else { break }
                    group.addTask { await self?.process(id, deep: false) }
                }
                while await group.next() != nil {
                    guard !Task.isCancelled, let id = queue.next() else { continue }
                    group.addTask { await self?.process(id, deep: false) }
                }
            }
            self?.isRunning = false
            self?.endBackgroundWindow()
        }
    }

    /// Marks failed pages pending again (the caller shows the call count first) and runs them.
    func retryFailed() {
        for index in job.pages.indices where job.pages[index].status == .failed {
            job.pages[index].status = .pending
        }
        persist()
        runPending()
    }

    /// One page again, with the OCR model (Haiku) or the tutor model (Sonnet, `deep`).
    func retry(pageID: UUID, deep: Bool) {
        guard !runningPageIDs.contains(pageID) else { return }
        retryTasks[pageID] = Task { [weak self] in
            await self?.process(pageID, deep: deep)
            self?.retryTasks[pageID] = nil
        }
    }

    /// Stops in-flight calls; their pages go back to pending and stay checkpointed for a later resume.
    func cancel() {
        runTask?.cancel()
        runTask = nil
        for task in retryTasks.values { task.cancel() }
        retryTasks.removeAll()
    }

    private func process(_ pageID: UUID, deep: Bool) async {
        guard let index = job.pageIndex(pageID), let source = job.source(for: job.pages[index]) else { return }
        let page = job.pages[index]
        runningPageIDs.insert(pageID)
        update(pageID) {
            $0.status = .running
            $0.errorMessage = nil
        }
        defer { runningPageIDs.remove(pageID) }

        do {
            let jobID = job.id
            let jpeg = try await Task.detached(priority: .userInitiated) {
                try ReconImaging.apiJPEG(jobID: jobID, page: page, source: source)
            }.value
            let model = deep ? try APIConfiguration.requireTutorModel() : try APIConfiguration.requireOCRModel()
            let client = try OpenAIClient.fromSettings(timeout: deep ? OpenAIClient.deepTimeout : OpenAIClient.timeout)
            let messages: [ChatMessage] = [
                .system(ReconPrompt.system),
                .user([
                    .text(ReconPlanning.scopeText(side: page.side, note: job.scopeNote)),
                    .jpeg(jpeg),
                    .text(ReconPrompt.userInstruction)
                ])
            ]
            let result = try await Self.chatWithRetry(client: client, model: model, messages: messages)
            UsageRecorder.record(result, purpose: deep ? .problemReconDeep : .problemRecon, in: context)
            let prepared = ReconHTML.prepare(reply: result.text)
            guard !prepared.html.isEmpty else { throw ReconError.emptyReply }
            update(pageID) {
                $0.html = prepared.html
                $0.status = .done
                $0.model = result.model
                $0.truncated = result.wasTruncated
                $0.unbalancedMath = prepared.unbalancedMath
                $0.callCount += 1
                $0.errorMessage = nil
                $0.updatedAt = Date()
            }
        } catch {
            let cancelled = Task.isCancelled || error is CancellationError
            update(pageID) {
                // A retry of a finished page keeps its previous HTML when the new call fails.
                if cancelled {
                    $0.status = $0.html.isEmpty ? .pending : .done
                } else {
                    $0.status = $0.html.isEmpty ? .failed : .done
                    $0.errorMessage = error.localizedDescription
                }
            }
        }
    }

    /// One retry after a short exponential backoff for rate limits, server errors and dropped connections.
    private static func chatWithRetry(client: OpenAIClient, model: String, messages: [ChatMessage]) async throws -> ChatResult {
        var attempt = 0
        while true {
            do {
                return try await client.chat(model: model, messages: messages, maxTokens: maxTokens)
            } catch {
                guard attempt == 0, isRetryable(error), !Task.isCancelled else { throw error }
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(2_000_000_000 * pow(2, Double(attempt - 1))))
            }
        }
    }

    private static func isRetryable(_ error: Error) -> Bool {
        switch error {
        case OpenAIClientError.http(let status, _):
            return status == 429 || status >= 500
        case OpenAIClientError.transport:
            return true
        default:
            return false
        }
    }

    // MARK: - Review edits

    func updateHTML(pageID: UUID, html: String) {
        guard page(pageID)?.html != html else { return }
        update(pageID) {
            $0.html = html
            $0.unbalancedMath = ReconHTML.escapeMathComparisons(html).unbalanced
            if $0.status != .running { $0.status = html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .failed : .done }
            $0.updatedAt = Date()
        }
    }

    /// Crops `rect` from the page photo and puts it where the `slot`-th `[그림 생략]` placeholder was.
    func insertFigure(pageID: UUID, slot: Int, rect: NormalizedRect) async throws {
        guard let page = page(pageID), let source = job.source(for: page) else { return }
        let jobID = job.id
        let dataURI = try await Task.detached(priority: .userInitiated) {
            try ReconImaging.figureDataURI(jobID: jobID, page: page, source: source, rect: rect)
        }.value
        guard let current = self.page(pageID)?.html,
              let replaced = ReconHTML.replacingFigureSlot(in: current, index: slot, imageDataURI: dataURI) else { return }
        updateHTML(pageID: pageID, html: replaced)
    }

    // MARK: - Persistence

    private func update(_ pageID: UUID, _ change: (inout ReconPage) -> Void) {
        guard let index = job.pageIndex(pageID) else { return }
        change(&job.pages[index])
        persist()
    }

    func persist() {
        do {
            try ReconJobStore.save(job)
            saveError = nil
        } catch {
            saveError = "작업 저장 실패: \(error.localizedDescription)"
        }
    }

    func deleteJobFiles() {
        cancel()
        ReconJobStore.delete(jobID: job.id)
    }

    // MARK: - Background grace period

    /// A few extra seconds when the app is backgrounded mid-run; calls cut off after that come back as failed pages.
    private func beginBackgroundWindow() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "ReconRun") { [weak self] in
            self?.endBackgroundWindow()
        }
    }

    private func endBackgroundWindow() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}
