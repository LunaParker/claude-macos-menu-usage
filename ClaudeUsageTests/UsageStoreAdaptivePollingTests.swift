//
//  UsageStoreAdaptivePollingTests.swift
//  ClaudeUsageTests
//
//  Polling slows to 15 minutes apart while no reading moves and nobody asks,
//  and returns to the chosen interval when one does.
//

import Foundation
import Testing
@testable import ClaudeUsage

@Suite("UsageStore adaptive polling")
struct UsageStoreAdaptivePollingTests {

    /// Starts polling, then lets `quiet` seconds pass one poll interval at a
    /// time with every reading unchanged.
    private func pollUnchanged(_ harness: StoreHarness, _ store: UsageStore, for quiet: Int, every interval: Int = 300) async {
        store.startPolling()
        await harness.scheduler.runDue()
        for _ in 0..<(quiet / interval) {
            harness.clock.advance(TimeInterval(interval))
            await harness.scheduler.runDue()
        }
    }

    @Test("polls keep the chosen interval until nothing has moved for 15 minutes, then come 15 minutes apart")
    func slowsAfterFifteenQuietMinutes() async {
        let harness = StoreHarness()
        let store = harness.makeStore()

        await pollUnchanged(harness, store, for: 600)
        #expect(harness.scheduler.pendingDelays == [.seconds(300)])

        harness.clock.advance(300)
        await harness.scheduler.runDue()
        #expect(harness.scheduler.pendingDelays == [.seconds(900)])
        #expect(harness.fetcher.tokens.count == 4)
    }

    @Test("a 10-minute interval slows to 15 minutes as well")
    func slowerChosenIntervalStillSlows() async {
        let harness = StoreHarness()
        harness.defaults.set(600, forKey: SettingsKeys.pollIntervalSeconds.name)
        let store = harness.makeStore()

        await pollUnchanged(harness, store, for: 600, every: 600)
        #expect(harness.scheduler.pendingDelays == [.seconds(600)])

        harness.clock.advance(600)
        await harness.scheduler.runDue()
        #expect(harness.scheduler.pendingDelays == [.seconds(900)])
    }

    @Test("a reading that moves brings the chosen interval back")
    func changeRestoresInterval() async {
        let harness = StoreHarness()
        let store = harness.makeStore()
        await pollUnchanged(harness, store, for: 900)

        harness.fetcher.responses = [.success(.sample(weekly: 11))]
        harness.clock.advance(900)
        await harness.scheduler.runDue()

        #expect(harness.fetcher.tokens.count == 5)
        #expect(harness.scheduler.pendingDelays == [.seconds(300)])
    }

    @Test("being asked for usage brings the chosen interval back", arguments: [
        UsageStore.Trigger.popover, .wake, .manual, .intent,
    ])
    func askingRestoresInterval(trigger: UsageStore.Trigger) async {
        let harness = StoreHarness()
        let store = harness.makeStore()
        await pollUnchanged(harness, store, for: 900)

        harness.clock.advance(120)
        await store.refresh(trigger: trigger)

        #expect(harness.fetcher.tokens.count == 5)
        #expect(harness.scheduler.pendingDelays == [.seconds(300)])
    }

    @Test("a retry or post-refresh check that finds nothing moved leaves the slow pace alone", arguments: [
        UsageStore.Trigger.retry, .postRefresh,
    ])
    func backgroundFetchStaysSlow(trigger: UsageStore.Trigger) async {
        let harness = StoreHarness()
        let store = harness.makeStore()
        await pollUnchanged(harness, store, for: 900)

        harness.clock.advance(120)
        await store.refresh(trigger: trigger)

        #expect(harness.fetcher.tokens.count == 5)
        #expect(harness.scheduler.pendingDelays == [.seconds(900)])
    }

    @Test("opening the popover while slowed rebooks the poll even when its own fetch is debounced")
    func debouncedPopoverStillRebooks() async {
        let harness = StoreHarness()
        let store = harness.makeStore()
        await pollUnchanged(harness, store, for: 900)

        harness.clock.advance(30)
        await store.refresh(trigger: .popover)

        #expect(harness.fetcher.tokens.count == 4)
        #expect(harness.scheduler.pendingDelays == [.seconds(300)])
    }

    /// Session and weekly readings, each with its reset that many seconds from the harness's start.
    private func usage(session: Double, sessionResetIn: TimeInterval?, weekly: Double, weeklyResetIn: TimeInterval?, from start: Date) -> UsageResponse {
        UsageResponse(
            fiveHour: UsageWindow(utilization: session, resetsAt: sessionResetIn.map { start.addingTimeInterval($0) }),
            sevenDay: UsageWindow(utilization: weekly, resetsAt: weeklyResetIn.map { start.addingTimeInterval($0) }),
            limits: nil,
            extraUsage: nil
        )
    }

    @Test("a used-up quota whose reset is far off, or unknown, slows like any other", arguments: [3 * 86_400.0, nil])
    func lockoutStillSlows(resetIn: TimeInterval?) async {
        let harness = StoreHarness()
        let store = harness.makeStore()
        harness.fetcher.responses = [.success(usage(session: 40, sessionResetIn: 1200, weekly: 100, weeklyResetIn: resetIn, from: harness.clock.now))]

        await pollUnchanged(harness, store, for: 900)

        #expect(harness.scheduler.pendingDelays == [.seconds(900)])
    }

    @Test("while slowed, the poll after the soonest used-up quota resets lands a minute after it")
    func slowPollLandsAfterReset() async {
        let harness = StoreHarness()
        let store = harness.makeStore()
        harness.fetcher.responses = [.success(usage(session: 100, sessionResetIn: 1500, weekly: 100, weeklyResetIn: 3 * 86_400, from: harness.clock.now))]

        await pollUnchanged(harness, store, for: 900)
        // 900 s in: the session resets in 600 s.
        #expect(harness.scheduler.pendingDelays == [.seconds(660)])

        harness.clock.advance(660)
        await harness.scheduler.runDue()
        // Its reset has passed; only the weekly one, days away, is left.
        #expect(harness.fetcher.tokens.count == 5)
        #expect(harness.scheduler.pendingDelays == [.seconds(900)])
    }

    /// Polls from the start, running each booking when it falls due, until `end` seconds have
    /// passed; returns when each fetch went out, in seconds from the start.
    private func pollTimes(_ harness: StoreHarness, _ store: UsageStore, until end: TimeInterval) async -> [TimeInterval] {
        let start = harness.clock.now
        var times: [TimeInterval] = []
        store.startPolling()
        while true {
            let fetches = harness.fetcher.tokens.count
            await harness.scheduler.runDue()
            let elapsed = harness.clock.now.timeIntervalSince(start)
            if harness.fetcher.tokens.count > fetches { times.append(elapsed) }
            guard elapsed < end, let next = harness.scheduler.pendingDelays.first else { return times }
            harness.clock.advance(next / .seconds(1))
        }
    }

    @Test("at the slow pace, the first poll after a used-up quota resets lands a minute after it, and no gap is shorter than the chosen interval",
          arguments: [(300, 1860.0), (600, 3120.0), (300, 259_260.0), (600, 259_500.0)])
    func firstPollAfterResetIsOnTime(interval: Int, resetIn: TimeInterval) async {
        let harness = StoreHarness()
        harness.defaults.set(interval, forKey: SettingsKeys.pollIntervalSeconds.name)
        let store = harness.makeStore()
        harness.fetcher.responses = [.success(usage(session: 40, sessionResetIn: nil, weekly: 100, weeklyResetIn: resetIn, from: harness.clock.now))]

        let times = await pollTimes(harness, store, until: resetIn + 60)

        #expect(times.first { $0 > resetIn } == resetIn + 60)
        #expect(zip(times.dropFirst(), times).allSatisfy { $0 - $1 >= TimeInterval(interval) })
    }

    @Test("the log says once when the quiet pace starts and once when it ends, however a reset times the polls between")
    func paceLinesFollowTheQuietSpell() async {
        let harness = StoreHarness()
        let store = harness.makeStore()
        harness.fetcher.responses = [.success(usage(session: 40, sessionResetIn: nil, weekly: 100, weeklyResetIn: 1860, from: harness.clock.now))]

        // Quiet from 900 s: booked 720, then 300 (the chosen interval) to land at the reset, then 900.
        _ = await pollTimes(harness, store, until: 1920)
        harness.fetcher.responses = [.success(.sample(weekly: 0))]
        harness.clock.advance(900)
        await harness.scheduler.runDue()

        let pace = harness.logged.compactMap { line in
            line.hasPrefix("Nothing has moved") ? "slowed" : line == "Polling at the chosen interval again" ? "chosen" : nil
        }
        #expect(pace == ["slowed", "chosen"])
    }

    @Test("the quiet booking leaves a span that gaps of the chosen interval to 15 minutes fill exactly", arguments: [
        // (chosen, seconds to a minute after the reset, booked delay)
        (300, nil, 900),
        (300, 200, 300),     // too close: the chosen interval still holds
        (300, 600, 600),     // within 15 minutes: straight to it
        (300, 1500, 900),    // leaves 600, one gap
        (300, 1020, 720),    // 15 minutes would leave 120; leave 300 instead
        (600, 1440, 840),    // leaves 600
        (600, 1980, 780),    // 15 minutes would leave 1080, too long for one gap and too short for two
        (600, 1020, 600),    // no split works; the soonest poll is the least late
        (900, 1000, 900),    // a 15-minute interval never polls sooner
    ] as [(Int, Int?, Int)])
    func quietDelayRule(chosen: Int, target: Int?, booked: Int) {
        #expect(UsageStore.quietDelay(chosen: .seconds(chosen), target: target.map { .seconds($0) }) == .seconds(booked))
    }

    @Test("a reset coming up sooner than the chosen interval doesn't bring a poll forward")
    func resetNeverShortensTheChosenInterval() async {
        let harness = StoreHarness()
        let store = harness.makeStore()
        harness.fetcher.responses = [.success(usage(session: 100, sessionResetIn: 1000, weekly: 40, weeklyResetIn: nil, from: harness.clock.now))]

        await pollUnchanged(harness, store, for: 900)

        #expect(harness.scheduler.pendingDelays == [.seconds(300)])
    }

    @Test("a failed fetch keeps the chosen interval, however quiet it has been")
    func failureKeepsInterval() async {
        let harness = StoreHarness()
        let store = harness.makeStore()
        await pollUnchanged(harness, store, for: 600)

        harness.fetcher.responses = [.failure(.http(503))]
        harness.clock.advance(300)
        await harness.scheduler.runDue()

        #expect(harness.scheduler.pendingDelays == [.seconds(30), .seconds(300)])
    }

    @Test("at the slow pace, Get Claude Usage fetches once the data is older than the chosen interval")
    func intentFetchesOlderDataWhenSlowed() async throws {
        let harness = StoreHarness()
        let store = harness.makeStore()
        await pollUnchanged(harness, store, for: 900)

        harness.clock.advance(300)
        _ = try await store.currentUsage(refreshFirst: false)
        #expect(harness.fetcher.tokens.count == 4)

        harness.clock.advance(1)
        _ = try await store.currentUsage(refreshFirst: false)
        #expect(harness.fetcher.tokens.count == 5)
        #expect(harness.scheduler.pendingDelays == [.seconds(300)])
    }

    @Test("outside the slow pace, Get Claude Usage answers from the data on hand, however old")
    func intentKeepsDataOnHandWhenNotSlowed() async throws {
        let harness = StoreHarness()
        let store = harness.makeStore()
        harness.fetcher.responses = [.success(.sample()), .failure(.http(503))]
        await store.refresh(trigger: .poll)
        harness.clock.advance(300)
        await store.refresh(trigger: .poll)

        harness.clock.advance(100)
        _ = try await store.currentUsage(refreshFirst: false)

        #expect(harness.fetcher.tokens.count == 2)
    }

    @Test("a retry whose success shows a moved reading brings the chosen interval back")
    func retrySeesChange() async {
        let harness = StoreHarness()
        let store = harness.makeStore()
        await pollUnchanged(harness, store, for: 900)

        harness.fetcher.responses = [.success(.sample(weekly: 11))]
        harness.clock.advance(120)
        await store.refresh(trigger: .retry)

        #expect(harness.scheduler.pendingDelays == [.seconds(300)])
    }

    @Test("a quick retry that succeeds with nothing moved goes back to the slow pace")
    func retryAfterFailureSlowsAgain() async {
        let harness = StoreHarness()
        let store = harness.makeStore()
        await pollUnchanged(harness, store, for: 900)

        harness.fetcher.responses = [.failure(.http(503)), .success(.sample())]
        harness.clock.advance(900)
        await harness.scheduler.runDue()
        #expect(harness.scheduler.pendingDelays == [.seconds(30), .seconds(300)])

        harness.clock.advance(30)
        await harness.scheduler.runDue()
        #expect(harness.scheduler.pendingDelays == [.seconds(900)])
    }
}

@Suite("UsageSnapshot readings")
struct UsageSnapshotReadingsTests {

    @Test("a later fetch with the same bars, or a reset time that moved, is not a change")
    func timesDoNotCount() {
        let first = UsageSnapshot.snapshot(session: 0.2, weekly: 0.4, fable: 0.1)
        var second = UsageSnapshot.snapshot(
            session: 0.2, sessionResetsAt: TestSnapshots.sessionWindow.addingTimeInterval(3600),
            weekly: 0.4, weeklyResetsAt: nil,
            fable: 0.1
        )
        second.fetchedAt = TestSnapshots.now.addingTimeInterval(300)

        #expect(first.hasSameReadings(as: second))
    }

    @Test("a bar that moves, appears or goes away is a change")
    func barsCount() {
        let base = UsageSnapshot.snapshot(session: 0.2, weekly: 0.4, fable: 0.1)

        #expect(!base.hasSameReadings(as: .snapshot(session: 0.21, weekly: 0.4, fable: 0.1)))
        #expect(!base.hasSameReadings(as: .snapshot(session: 0.2, weekly: 0.41, fable: 0.1)))
        #expect(!base.hasSameReadings(as: .snapshot(session: 0.2, weekly: 0.4, fable: 0.11)))
        #expect(!base.hasSameReadings(as: .snapshot(session: nil, weekly: 0.4, fable: 0.1)))
        #expect(!base.hasSameReadings(as: .snapshot(session: 0.2, weekly: 0.4, fable: nil)))

        // The same two fills, but on different bars.
        let sessionAndWeekly = UsageSnapshot.snapshot(session: 0.4, weekly: 0.1, fable: nil)
        #expect(!sessionAndWeekly.hasSameReadings(as: .snapshot(session: nil, weekly: 0.4, fable: 0.1)))
    }

    @Test("Extra Usage spend that moves is a change")
    func extraUsageCounts() {
        var before = UsageSnapshot.snapshot()
        before.extraUsage = .init(fraction: 0.1, percentLabel: "10%", used: 100, monthlyLimit: 1000)
        var after = before
        after.extraUsage = .init(fraction: 0.1, percentLabel: "10%", used: 101, monthlyLimit: 1000)

        #expect(before.hasSameReadings(as: before))
        #expect(!before.hasSameReadings(as: after))
    }
}
