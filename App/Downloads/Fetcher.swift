import Foundation
import StashKit

/// Downloads files through iOS itself, which carries on while Stash is in the background or suspended.
final class Fetcher: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let id = "app.stashfm.ios.downloads"
    static let shared: Fetcher = {
        let c = URLSessionConfiguration.background(withIdentifier: id)
        c.sessionSendsLaunchEvents = true
        c.httpCookieStorage = nil
        c.urlCache = nil
        return Fetcher(c)
    }()

    private struct Job {
        let progress: @Sendable (Double) async -> Void
        let done: CheckedContinuation<URL, any Error>
        var result: Result<URL, any Error>?
        var shown = 0.0
    }

    private let lock = NSLock()
    private var jobs: [Int: Job] = [:]
    private var waking: [CheckedContinuation<Void, Never>] = []
    private var session: URLSession!

    init(_ configuration: URLSessionConfiguration) {
        super.init()
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        // Left from a Stash that iOS has ended since: nobody waits for them, and their songs are still in the queue.
        let left = session!
        left.getAllTasks { [weak self] tasks in
            guard let self else { return }
            let known = self.lock.withLock { Set(self.jobs.keys) }
            for task in tasks where !known.contains(task.taskIdentifier) { task.cancel() }
        }
    }

    /// Downloads to a temporary file, which the caller removes.
    func fetch(_ request: URLRequest, progress: @escaping @Sendable (Double) async -> Void) async throws -> URL {
        let task = session.downloadTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                lock.withLock { jobs[task.taskIdentifier] = Job(progress: progress, done: done) }
                // Cancelled before the job was there to be told: nobody else will say so.
                if Task.isCancelled, let job = lock.withLock({ jobs.removeValue(forKey: task.taskIdentifier) }) { return job.done.resume(throwing: CancellationError()) }
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    /// Returns once iOS has handed over everything that came in while Stash was away.
    func delivered() async {
        await withCheckedContinuation { c in lock.withLock { waking.append(c) } }
    }

    // MARK: From iOS

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let part = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        // Every hundredth is enough for a bar.
        let tell = lock.withLock { () -> (@Sendable (Double) async -> Void)? in
            guard let job = jobs[downloadTask.taskIdentifier], part - job.shown >= 0.01 else { return nil }
            jobs[downloadTask.taskIdentifier]?.shown = part
            return job.progress
        }
        if let tell { Task { await tell(part) } }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let result = Result { () throws -> URL in
            if let status = (downloadTask.response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status) { throw ServiceProblem.refused(status) }
            // iOS deletes its own as soon as this returns.
            let kept = URL.temporaryDirectory.appending(path: UUID().uuidString + ".m4a")
            try FileManager.default.moveItem(at: location, to: kept)
            return kept
        }
        let isWanted = lock.withLock { () -> Bool in
            jobs[downloadTask.taskIdentifier]?.result = result
            return jobs[downloadTask.taskIdentifier] != nil
        }
        if !isWanted, case .success(let file) = result { try? FileManager.default.removeItem(at: file) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let job = lock.withLock({ jobs.removeValue(forKey: task.taskIdentifier) }) else { return }
        job.done.resume(with: job.result ?? .failure(error ?? URLError(.unknown)))
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        for c in lock.withLock({ () -> [CheckedContinuation<Void, Never>] in defer { waking = [] }; return waking }) { c.resume() }
    }
}
