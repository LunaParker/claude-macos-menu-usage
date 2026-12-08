//
//  UsageStoreCancellationTests.swift
//  ClaudeUsageTests
//
//  Cancelling the task that runs a refresh (a Shortcut stopped mid-run)
//  must not read as the network failing, and a refresh that succeeds must
//  not cancel the scheduled task it is running in.
//

import Foundation
import Testing
@testable import ClaudeUsage

@Suite("UsageStore cancellation")
struct UsageStoreCancellationTests {

    @Test("a cancelled request is not a network failure")
    func cancelledRequestIsNotOffline() async {
        let harness = StoreHarness()
        let store = harness.makeStore()
        harness.fetcher.responses = [.failure(.transport(URLError(.cancelled)))]

        await store.refresh(trigger: .poll)

        #expect(store.failure == nil)
        #expect(harness.scheduler.pendingDelays.isEmpty)
    }

    /// On the live scheduler the post-refresh check runs inside the booking
    /// that its own success cancels; the resets request comes after that.
    @Test("a post-refresh check that ends the outage still checks the limit resets")
    func postRefreshSuccessStillChecksResets() async {
        let harness = StoreHarness()
        harness.keychain.next = .success(TestCredentials.valid(token: "old", expiresIn: -60))
        let store = harness.makeStore(scheduler: FastLiveScheduler())
        await store.refresh(trigger: .poll)

        harness.keychain.next = .success(TestCredentials.valid(token: "new"))
        harness.refresher.exitLast()
        await settle { store.auth == .ok && !store.isRefreshing }

        #expect(harness.fetcher.tokens == ["new"])
        #expect(harness.resets.calls.map(\.token) == ["new"])
        #expect(store.limitResets?.grants.map(\.id) == ["weekly"])
        #expect(store.limitResetsCheckedAt != nil)
    }

    /// The quick retry runs inside the booking that its own success cancels.
    @Test("a quick retry that succeeds still checks the limit resets")
    func retrySuccessStillChecksResets() async {
        let harness = StoreHarness()
        harness.fetcher.responses = [.failure(.http(503)), .success(.sample())]
        let store = harness.makeStore(scheduler: FastLiveScheduler())

        await store.refresh(trigger: .poll)
        await settle { store.snapshot != nil && !store.isRefreshing }

        #expect(harness.fetcher.tokens.count == 2)
        #expect(store.limitResets?.grants.map(\.id) == ["weekly"])
        #expect(store.limitResetsCheckedAt != nil)
    }

    /// The rerun happens inside the retry's booking, after the retry's own
    /// success has cancelled it.
    @Test("a manual retry that arrives during a quick retry still fetches once it ends")
    func rerunAfterQuickRetryStillFetches() async {
        let harness = StoreHarness()
        harness.fetcher.responses = [.failure(.http(503)), .success(.sample())]
        harness.fetcher.delay = .milliseconds(100)
        let store = harness.makeStore(scheduler: FastLiveScheduler())
        await store.refresh(trigger: .poll)

        await settle { store.isRefreshing }  // the quick retry is in flight
        await store.refresh(trigger: .manual)  // queued as a rerun
        await settle { harness.notifier.evaluated.count == 2 }

        #expect(harness.notifier.evaluated.count == 2)
        #expect(harness.fetcher.tokens.count == 3)
    }

    /// Waits up to two seconds for work the live scheduler runs on its own.
    private func settle(until done: () -> Bool) async {
        for _ in 0..<200 where !done() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}
