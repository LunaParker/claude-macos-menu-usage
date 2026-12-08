//
//  Scheduler.swift
//  Menu Bar Usage for Claude
//
//  Delayed work on the main actor (polls, retries, post-refresh checks),
//  behind a protocol so tests can run it on demand.
//

import Foundation

protocol Scheduler: AnyObject {
    @discardableResult
    func schedule(after delay: Duration, _ work: @escaping @MainActor () async -> Void) -> ScheduledWork
}

final class ScheduledWork {
    private let onCancel: () -> Void

    init(onCancel: @escaping () -> Void) {
        self.onCancel = onCancel
    }

    func cancel() {
        onCancel()
    }
}

final class LiveScheduler: Scheduler {
    func schedule(after delay: Duration, _ work: @escaping @MainActor () async -> Void) -> ScheduledWork {
        var hasStarted = false
        let task = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            hasStarted = true
            await work()
        }
        // Only the wait can be cancelled: a refresh that succeeds cancels the
        // retry or post-refresh booking it may be running in.
        return ScheduledWork { if !hasStarted { task.cancel() } }
    }
}
