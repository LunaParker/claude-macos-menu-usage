//
//  UsageStoreResetsTests.swift
//  ClaudeUsageTests
//
//  The store's resets request: it follows a successful usage fetch when the
//  policy says it's due, and its failures never touch the bars.
//

import Foundation
import Testing
@testable import ClaudeUsage

@Suite("UsageStore limit resets")
struct UsageStoreResetsTests {

    @Test("the first success fetches the resets with the token and the installed version")
    func firstSuccessFetches() async {
        let harness = StoreHarness()
        let store = harness.makeStore()

        await store.refresh(trigger: .manual)

        #expect(harness.resets.calls.map(\.token) == ["token-1"])
        #expect(harness.resets.calls.map(\.version) == ["2.1.322"])
        #expect(store.limitResets?.grants.map(\.id) == ["weekly"])
        #expect(store.limitResetsCheckedAt == harness.clock.now)
        #expect(store.limitResetsUnavailableReason == nil)
        #expect(store.networkRequestCount == 2)
    }

    @Test("another success inside the hour doesn't ask again; one an hour later does")
    func hourlyCadence() async {
        let harness = StoreHarness()
        let store = harness.makeStore()
        await store.refresh(trigger: .manual)

        harness.clock.advance(30 * 60)
        await store.refresh(trigger: .manual)
        #expect(harness.resets.calls.count == 1)

        harness.clock.advance(30 * 60)
        await store.refresh(trigger: .manual)
        #expect(harness.resets.calls.count == 2)
    }

    @Test("a dropped bar asks again after five minutes")
    func afterChange() async {
        let harness = StoreHarness()
        let store = harness.makeStore()
        harness.fetcher.responses = [.success(.sample(weekly: 90)), .success(.sample(weekly: 0))]
        await store.refresh(trigger: .manual)

        harness.clock.advance(5 * 60)
        await store.refresh(trigger: .manual)

        #expect(harness.resets.calls.count == 2)
    }

    @Test("an ineligible account has no resets and records why")
    func ineligible() async {
        let harness = StoreHarness()
        harness.resets.responses = [.success(LimitResetsBlock(eligible: false, ineligibleReason: "surface", grants: []))]
        let store = harness.makeStore()

        await store.refresh(trigger: .manual)

        #expect(store.limitResets == nil)
        #expect(store.limitResetsUnavailableReason == "surface")
    }

    @Test("without a claude version nothing is sent")
    func noVersion() async {
        let harness = StoreHarness()
        harness.cliVersion.value = nil
        let store = harness.makeStore()

        await store.refresh(trigger: .manual)

        #expect(harness.resets.calls.isEmpty)
        #expect(store.limitResets == nil)
        #expect(store.limitResetsUnavailableReason == "claude version unknown")
        #expect(store.networkRequestCount == 1)
    }

    @Test("a failed resets request keeps the last resets and leaves the usage alone")
    func failureKeepsResets() async {
        let harness = StoreHarness()
        harness.resets.responses = [.success(.eligibleSample()), .failure(.rateLimited(retryAfter: 60))]
        let store = harness.makeStore()
        await store.refresh(trigger: .manual)

        harness.clock.advance(60 * 60)
        await store.refresh(trigger: .manual)

        #expect(harness.resets.calls.count == 2)
        #expect(store.limitResets?.grants.map(\.id) == ["weekly"])
        #expect(store.failure == nil)
        #expect(store.rateLimitedUntil == nil)
        #expect(store.snapshot != nil)
    }

    @Test("a failed usage fetch never asks for resets")
    func usageFailure() async {
        let harness = StoreHarness()
        harness.fetcher.responses = [.failure(.http(503))]
        let store = harness.makeStore()

        await store.refresh(trigger: .manual)

        #expect(harness.resets.calls.isEmpty)
        #expect(harness.notifier.evaluatedResets.isEmpty)
    }

    @Test("each success hands the resets to the notifier once they've been checked")
    func notifies() async {
        let harness = StoreHarness()
        harness.resets.responses = [.failure(.http(500)), .success(.eligibleSample())]
        let store = harness.makeStore()

        await store.refresh(trigger: .manual)
        #expect(harness.notifier.evaluatedResets.isEmpty)

        harness.clock.advance(60 * 60)
        await store.refresh(trigger: .manual)
        harness.clock.advance(60)
        await store.refresh(trigger: .manual)
        #expect(harness.notifier.evaluatedResets.map { $0.grants.map(\.id) } == [["weekly"], ["weekly"]])
    }

    @Test("the simulated reset reaches the notifier while it's switched on")
    func simulatedReachesNotifier() async {
        let harness = StoreHarness()
        harness.defaults.set(true, forKey: SettingsKeys.simulateLimitReset.name)
        harness.resets.responses = [.success(LimitResetsBlock(eligible: false, ineligibleReason: "surface", grants: []))]
        let store = harness.makeStore()

        await store.refresh(trigger: .manual)

        #expect(harness.notifier.evaluatedResets.map { $0.grants.map(\.id) } == [["simulated-weekly-reset"]])
    }

    // MARK: Nothing wants the resets

    private static let resetAlertKeys = [
        SettingsKeys.notifyResetAtLimit.name, SettingsKeys.notifyResetExpiring.name, SettingsKeys.notifyNewReset.name,
    ]

    /// Hides the resets in the popover and switches all three reset alerts off.
    private func switchResetsOff(_ defaults: UserDefaults) {
        defaults.set(ResetVisibility.never.rawValue, forKey: SettingsKeys.showLimitResets.name)
        for key in Self.resetAlertKeys { defaults.set(false, forKey: key) }
    }

    @Test("with resets hidden and all three reset alerts off, the resets aren't asked for")
    func switchedOffAsksNothing() async {
        let harness = StoreHarness()
        switchResetsOff(harness.defaults)
        let store = harness.makeStore()

        await store.refresh(trigger: .manual)
        #expect(store.networkRequestCount == 1)

        harness.clock.advance(300)
        await store.refresh(trigger: .manual)

        #expect(harness.resets.calls.isEmpty)
        #expect(harness.notifier.evaluatedResets.isEmpty)
        #expect(harness.notifier.stoppedResetChecks == 1)
    }

    @Test("a 429 while the checks are stopped doesn't hold back the first check after switching back on")
    func holdDoesNotOutliveStoppedChecks() async {
        let harness = StoreHarness()
        switchResetsOff(harness.defaults)
        harness.fetcher.responses = [.success(.sample()), .failure(.rateLimited(retryAfter: nil)), .success(.sample())]
        let store = harness.makeStore()
        await store.refresh(trigger: .manual)
        harness.clock.advance(300)
        await store.refresh(trigger: .manual)
        harness.clock.advance(300)
        await store.refresh(trigger: .manual)

        harness.defaults.set(true, forKey: SettingsKeys.notifyNewReset.name)
        harness.clock.advance(3600)
        await store.refresh(trigger: .manual)

        #expect(harness.resets.calls.count == 1)
    }

    @Test("one thing that still wants the resets is enough to ask", arguments: [
        SettingsKeys.showLimitResets.name, SettingsKeys.notifyResetAtLimit.name,
        SettingsKeys.notifyResetExpiring.name, SettingsKeys.notifyNewReset.name,
    ])
    func oneConsumerIsEnough(key: String) async {
        let harness = StoreHarness()
        switchResetsOff(harness.defaults)
        if key == SettingsKeys.showLimitResets.name {
            harness.defaults.set(ResetVisibility.atLimit.rawValue, forKey: key)
        } else {
            harness.defaults.set(true, forKey: key)
        }
        let store = harness.makeStore()

        await store.refresh(trigger: .manual)

        #expect(harness.resets.calls.count == 1)
        #expect(harness.notifier.stoppedResetChecks == 0)
    }

    @Test("switching the resets off drops what was held; switching an alert back on asks at the next success")
    func switchedBackOnAsksAtOnce() async {
        let harness = StoreHarness()
        let store = harness.makeStore()
        await store.refresh(trigger: .manual)
        #expect(store.limitResets != nil)

        switchResetsOff(harness.defaults)
        harness.clock.advance(300)
        await store.refresh(trigger: .manual)
        #expect(store.limitResets == nil)
        #expect(store.limitResetsCheckedAt == nil)
        #expect(harness.resets.calls.count == 1)

        harness.defaults.set(true, forKey: SettingsKeys.notifyNewReset.name)
        harness.clock.advance(300)
        await store.refresh(trigger: .manual)
        #expect(harness.resets.calls.count == 2)
        #expect(store.limitResets?.grants.map(\.id) == ["weekly"])
    }

    @Test("a check that fails after switching back on doesn't keep the switched-off state")
    func failedCheckAfterSwitchingBackOn() async {
        let harness = StoreHarness()
        switchResetsOff(harness.defaults)
        harness.resets.responses = [.failure(.http(500)), .success(.eligibleSample())]
        let store = harness.makeStore()
        await store.refresh(trigger: .manual)
        #expect(store.limitResetsUnavailableReason != nil)

        harness.defaults.set(true, forKey: SettingsKeys.notifyNewReset.name)
        harness.clock.advance(300)
        await store.refresh(trigger: .manual)
        #expect(harness.resets.calls.count == 1)
        #expect(store.limitResetsUnavailableReason == nil)

        // Off and on again inside the hour: the failed attempt's time must not hold the next check back.
        switchResetsOff(harness.defaults)
        harness.clock.advance(300)
        await store.refresh(trigger: .manual)
        harness.defaults.set(true, forKey: SettingsKeys.notifyNewReset.name)
        harness.clock.advance(300)
        await store.refresh(trigger: .manual)
        #expect(harness.resets.calls.count == 2)
        #expect(harness.notifier.stoppedResetChecks == 2)
    }
}
