//
//  UsageStoreRateLimitTests.swift
//  ClaudeUsageTests
//
//  Repeated 429s. On 2026-12-05 five of them carried Retry-After: 0: the
//  request sent the moment a flat 300 s cooldown ended drew another, and so
//  did the resets request sent right behind the first good poll.
//

import Foundation
import Testing
@testable import ClaudeUsage

@Suite("UsageStore repeated rate limits")
struct UsageStoreRateLimitTests {

    @Test("each 429 in a row doubles the cooldown")
    func consecutiveCooldownsDouble() async {
        let harness = StoreHarness()
        let store = harness.makeStore()
        harness.fetcher.responses = [.failure(.rateLimited(retryAfter: nil))]

        await store.refresh()
        #expect(store.rateLimitedUntil == harness.clock.now.addingTimeInterval(300))

        harness.clock.advance(300)
        await store.refresh()
        #expect(store.rateLimitedUntil == harness.clock.now.addingTimeInterval(600))

        harness.clock.advance(600)
        await store.refresh()
        #expect(store.rateLimitedUntil == harness.clock.now.addingTimeInterval(1200))
        #expect(harness.fetcher.tokens.count == 3)
    }

    @Test("a success ends the run, so the next 429 cools down for the base time again")
    func successEndsTheRun() async {
        let harness = StoreHarness()
        let store = harness.makeStore()
        harness.fetcher.responses = [
            .failure(.rateLimited(retryAfter: nil)), .failure(.rateLimited(retryAfter: nil)),
            .success(.sample()), .failure(.rateLimited(retryAfter: nil)),
        ]
        await store.refresh()
        harness.clock.advance(300)
        await store.refresh()
        harness.clock.advance(600)
        await store.refresh()
        #expect(store.rateLimitedUntil == nil)

        await store.refresh()

        #expect(store.rateLimitedUntil == harness.clock.now.addingTimeInterval(300))
    }

    @Test("the first success after a 429 leaves the limit resets alone; the next one asks")
    func resetsWaitOutTheFirstSuccess() async {
        let harness = StoreHarness()
        let store = harness.makeStore()
        harness.fetcher.responses = [.failure(.rateLimited(retryAfter: nil)), .success(.sample())]
        await store.refresh()

        harness.clock.advance(300)
        await store.refresh()
        #expect(store.snapshot != nil)
        #expect(harness.resets.calls.isEmpty)

        harness.clock.advance(300)
        await store.refresh()
        #expect(harness.resets.calls.count == 1)
    }

    @Test("a check the 429 put off is made at the next success, though nothing else makes it due")
    func putOffCheckIsStillOwed() async {
        let harness = StoreHarness()
        let store = harness.makeStore()
        harness.fetcher.responses = [
            .success(.sample(weekly: 90)), .failure(.rateLimited(retryAfter: nil)),
            .success(.sample(weekly: 0)), .success(.sample(weekly: 0)),
        ]
        await store.refresh()
        harness.clock.advance(600)
        await store.refresh()

        // The weekly bar dropped, which makes a check due, but this is the first success after the 429.
        harness.clock.advance(300)
        await store.refresh()
        #expect(harness.resets.calls.count == 1)

        harness.clock.advance(300)
        await store.refresh()
        #expect(harness.resets.calls.count == 2)
    }
}
