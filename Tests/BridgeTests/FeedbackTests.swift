@testable import Bridge
import Foundation
import Testing

/// What feedback sends. A mistake here doesn't look broken: system details or an email would go along
/// after the tester switched them off or left them out, or feedback would go nowhere.
@Suite struct FeedbackTests {
    func report(message: String = "It crashed", email: String = "", details: Bool = true) -> FeedbackReport {
        FeedbackReport(kind: .bug, message: message, email: email, includesDetails: details,
                       details: ["bridge": "1.2.4", "macOS": "26.1.0"])
    }

    @Test func detailsOnlyWhileSwitchedOn() {
        #expect(report(details: true).payload["details"] != nil)
        #expect(report(details: false).payload["details"] == nil)
    }

    @Test func emailOnlyWhenGiven() {
        #expect(report(email: "  ").payload["email"] == nil)
        #expect(report(email: " a@b.no ").payload["email"] as? String == "a@b.no")
    }

    @Test func messageIsTrimmedAndRequired() {
        #expect(report(message: "  hi \n").payload["message"] as? String == "hi")
        #expect(!report(message: " \n ").canSend)
        #expect(!report(message: String(repeating: "x", count: FeedbackReport.maxMessageLength + 1)).canSend)
    }

    @Test func wrongEmailHoldsSend() {
        #expect(!report(email: "oliver").canSend)
        #expect(!report(email: "a@b").canSend)
        #expect(report(email: "a@b.no").canSend)
        #expect(report(email: "").canSend)
    }

    @Test func endpointFollowsThePing() {
        let ping = URL(string: "https://bridge-usage.example.workers.dev/ping")
        #expect(FeedbackReport.endpoint(fromPing: ping)?.absoluteString == "https://bridge-usage.example.workers.dev/feedback")
        #expect(FeedbackReport.endpoint(fromPing: nil) == nil)
        #expect(FeedbackReport.endpoint(fromPing: URL(string: "https://example.com/other")) == nil)
    }
}
