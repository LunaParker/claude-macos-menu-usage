//
//  SchedulerTests.swift
//  ClaudeUsageTests
//
//  The live scheduler's cancellation: a booking can be cancelled while it
//  waits, but work that has started runs on, because a refresh that succeeds
//  cancels the retry or post-refresh booking it may be running in.
//

import Foundation
import Testing
@testable import ClaudeUsage

@Suite("LiveScheduler")
struct SchedulerTests {

    @Test("work that cancels its own booking carries on in an uncancelled task")
    func selfCancelLeavesWorkRunning() async {
        let scheduler = LiveScheduler()
        var booking: ScheduledWork?
        var cancelledMidWork: Bool?

        booking = scheduler.schedule(after: .zero) {
            booking?.cancel()
            cancelledMidWork = Task.isCancelled
        }
        for _ in 0..<200 where cancelledMidWork == nil {
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(cancelledMidWork == false)
    }

    @Test("a booking cancelled while it waits never runs")
    func cancelDuringWait() async {
        let scheduler = LiveScheduler()
        var ran = false

        let booking = scheduler.schedule(after: .milliseconds(150)) { ran = true }
        try? await Task.sleep(for: .milliseconds(30))  // its task is now waiting
        booking.cancel()
        try? await Task.sleep(for: .milliseconds(400))

        #expect(!ran)
    }
}
