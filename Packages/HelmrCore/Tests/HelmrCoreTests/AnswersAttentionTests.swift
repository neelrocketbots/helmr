import Foundation
import Testing
@testable import HelmrCore

private func context(_ attention: AttentionKind?) -> AnswerContext {
    AnswerContext(job: nil, repairedAt: nil, now: Date(timeIntervalSince1970: 1_800_000_000), onACPower: true,
                  keepsAwakeOnBattery: false, formatTime: { _ in "14:43" }, attention: attention)
}

@Test func theFixFollowsTheAttentionKind() {
    let state = RunnerState.needsAttention("Helmr could not stop this paused runner: Operation not permitted")
    #expect(AnswerBuilder.answer(for: state, context: context(.credentialRejected)).fix == .signInAgain)
    #expect(AnswerBuilder.answer(for: state, context: context(.cannotStopRunner)).fix == .checkAgain)
    #expect(AnswerBuilder.answer(for: state, context: context(.repairFailed)).fix == .retry)
}

@Test func withoutAKindTheMessageStillDecides() {
    let rejected = RunnerState.needsAttention(GitHubError.unauthorized.explanation)
    #expect(AnswerBuilder.answer(for: rejected, context: context(nil)).fix == .signInAgain)
    #expect(AnswerBuilder.answer(for: .needsAttention("other"), context: context(nil)).fix == .retry)
}

@Test func theOldInitialiserStillCompiles() {
    let old = AnswerContext(job: nil, repairedAt: nil, now: Date(), onACPower: true,
                            keepsAwakeOnBattery: false, formatTime: { _ in "" })
    #expect(old.attention == nil)
}

@Test func aRejectedTokenThatBlocksTheAnswerOffersSignIn() {
    let rejected = AnswerBuilder.answer(for: .unknown(GitHubError.unauthorized.explanation), context: context(nil))
    #expect(rejected.headline == "Can’t tell")
    #expect(rejected.fix == .signInAgain)
    let offline = AnswerBuilder.answer(for: .unknown("GitHub cannot be reached: offline"), context: context(nil))
    #expect(offline.fix == .checkAgain)
}
