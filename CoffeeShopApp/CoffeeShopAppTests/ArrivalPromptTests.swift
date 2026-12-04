import Foundation
import Testing
@testable import CoffeeShopApp

/// Arrival prompt delivery and cancellation decisions (Sprint 3 rules,
/// tightened after the Dec 4, 2026 field test: driving past Madcap
/// Coffee fired a prompt on Risha's phone because iOS delivered the
/// region exit too late to cancel the scheduled notification).
@MainActor
struct ArrivalPromptTests {
    @Test func briefStayRuleStaysFiveMinutes() {
        #expect(CheckInManager.briefStaySeconds == 300)
    }

    @Test func freshFixAtTheShopDelivers() {
        #expect(CheckInManager.shouldDeliverPrompt(distance: 40, locationAge: 10))
        #expect(CheckInManager.shouldDeliverPrompt(distance: 150, locationAge: 120))
    }

    @Test func freshFixFarFromTheShopDoesNotDeliver() {
        #expect(!CheckInManager.shouldDeliverPrompt(distance: 151, locationAge: 10))
        #expect(!CheckInManager.shouldDeliverPrompt(distance: 2_000, locationAge: 5))
    }

    @Test func staleFixNeverDelivers() {
        #expect(!CheckInManager.shouldDeliverPrompt(distance: 20, locationAge: 121))
        #expect(!CheckInManager.shouldDeliverPrompt(distance: 0, locationAge: 3_600))
    }

    @Test func missingFixNeverDelivers() {
        #expect(!CheckInManager.shouldDeliverPrompt(distance: nil, locationAge: 10))
        #expect(!CheckInManager.shouldDeliverPrompt(distance: 20, locationAge: nil))
        #expect(!CheckInManager.shouldDeliverPrompt(distance: nil, locationAge: nil))
    }

    @Test func scheduledPromptCancelsOnceClearlyGone() {
        #expect(CheckInManager.shouldCancelScheduledPrompt(distance: 301))
        #expect(CheckInManager.shouldCancelScheduledPrompt(distance: 5_000))
    }

    @Test func scheduledPromptSurvivesWhileStillNear() {
        #expect(!CheckInManager.shouldCancelScheduledPrompt(distance: 300))
        #expect(!CheckInManager.shouldCancelScheduledPrompt(distance: 80))
        #expect(!CheckInManager.shouldCancelScheduledPrompt(distance: nil))
    }
}
