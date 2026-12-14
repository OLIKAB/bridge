import Foundation
import Shared
import SwiftUI

/// What a tester is telling us: a bug, an idea or anything else. The worker files it as a GitHub issue
/// with a label of this name (`telemetry/src/index.js`), so the names must stay in step with it.
enum FeedbackKind: String, CaseIterable, Identifiable {
    case bug, idea, other

    var id: Self { self }

    var title: String {
        switch self {
        case .bug: "Bug"
        case .idea: "Idea"
        case .other: "Other"
        }
    }

    var prompt: String {
        switch self {
        case .bug: "What happened, and what did you expect?"
        case .idea: "What would make Bridge better for you?"
        case .other: "What's on your mind?"
        }
    }
}

/// One piece of feedback as it's sent, a plain value so what goes out can be tested: the message, an
/// email only if the tester gave one, and the system details only while they're switched on. Nothing
/// about the user's repositories, paths or names is ever in it, and no install id, so feedback can't be
/// tied to the anonymous daily count.
struct FeedbackReport: Equatable {
    static let maxMessageLength = 5000

    var kind: FeedbackKind
    var message: String
    var email: String
    var includesDetails: Bool
    var details: [String: String]

    var trimmedMessage: String { message.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// An email that is there but can't be one: Send waits until it's fixed or emptied, rather than
    /// sending a reply address nobody can use.
    var emailLooksWrong: Bool {
        let email = trimmedEmail
        guard !email.isEmpty else { return false }
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count != 2 || parts[0].isEmpty || !parts[1].contains(".") || email.contains(" ") || email.count > 200
    }

    var canSend: Bool {
        !trimmedMessage.isEmpty && trimmedMessage.count <= Self.maxMessageLength && !emailLooksWrong
    }

    var payload: [String: Any] {
        var body: [String: Any] = ["kind": kind.rawValue, "message": trimmedMessage]
        if !trimmedEmail.isEmpty { body["email"] = trimmedEmail }
        if includesDetails { body["details"] = details }
        return body
    }

    /// The worker's feedback address: the daily ping's (`UsagePingURL`, ending in /ping) with /feedback
    /// in its place, so a build has one endpoint to set and a fork without one sends nothing at all.
    static func endpoint(fromPing ping: URL?) -> URL? {
        guard let ping, ping.lastPathComponent == "ping" else { return nil }
        return ping.deletingLastPathComponent().appendingPathComponent("feedback")
    }
}

/// The system details sent with feedback while "Include system details" is on, and the line under the
/// form that names them, so the tester sees exactly what goes along.
@MainActor
enum FeedbackDetails {
    static func current(repositoryCount: Int) -> [String: String] {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        var details: [String: String] = [
            "bridge": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev",
            "macOS": "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            "mac": macModel ?? "unknown",
            "arch": arch,
            "repositories": String(repositoryCount),
            "tab": PanelState.shared.tab == .servers ? "servers" : "repos",
        ]
        let agent = AgentStatus.shared.info
        if AgentStatus.shared.agentChoice != CodingAgents.none {
            details["agent"] = agent.isInstalled ? agent.id : "\(agent.id) (not installed)"
            if AgentUpdate.shared.checkedAgent == agent.id, let version = AgentUpdate.shared.installed {
                details["agentVersion"] = version
            }
        }
        if let terminal = Terminals.current { details["terminal"] = terminal.id }
        return details
    }

    /// "Bridge 1.2.4, macOS 26.1.0, Mac16,1, Claude Code and Ghostty": the details in words.
    static func summary(_ details: [String: String]) -> String {
        var parts = ["Bridge \(details["bridge"] ?? "")", "macOS \(details["macOS"] ?? "")"]
        if let mac = details["mac"] { parts.append(mac) }
        if let id = details["agent"]?.split(separator: " ").first {
            parts.append(CodingAgents.agent(id: String(id))?.name ?? String(id))
        }
        if let terminal = Terminals.current, details["terminal"] == terminal.id { parts.append(terminal.name) }
        return parts.count > 1 ? parts.dropLast().joined(separator: ", ") + " and " + parts.last! : parts[0]
    }

    /// The model identifier (Mac16,1): which Mac, without anything that identifies this one.
    private static var macModel: String? {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var model = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &model, &size, nil, 0) == 0 else { return nil }
        return String(cString: model)
    }
}

enum FeedbackSender {
    static var endpoint: URL? { FeedbackReport.endpoint(fromPing: UsagePing.endpoint) }

    /// Sends it, or says in a few words why it couldn't go, for the form to show.
    static func send(_ report: FeedbackReport) async -> String? {
        guard let endpoint else { return "This copy of Bridge has nowhere to send feedback." }
        var request = URLRequest(url: endpoint, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: report.payload)
        // No cookies or cache, as for the daily ping: the request carries nothing but the body.
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (_, response) = try? await session.data(for: request) else {
            return "Couldn't reach Bridge's server. Check the connection and try again."
        }
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200..<300: return nil
        case 429: return "Too much feedback from here in a short while. Try again in a few minutes."
        default: return "Bridge's server didn't take it. Try again later."
        }
    }
}

/// Send feedback, a page of the panel (`PanelPage.feedback`) from either tab's ⋯ menu: what kind, the
/// message, an email for a reply if wanted, and the system details named in full under a switch, so
/// nothing goes along unseen. The message stays if sending fails.
struct FeedbackForm: View {
    let store: RepoStore
    let dismiss: () -> Void

    @AppStorage("feedbackIncludesDetails") private var includesDetails = true
    @AppStorage("feedbackEmail") private var savedEmail = ""
    @State private var kind = FeedbackKind.bug
    @State private var message = ""
    @State private var email = ""
    @State private var isSending = false
    @State private var error: String?
    @FocusState private var messageFocused: Bool

    private var details: [String: String] { FeedbackDetails.current(repositoryCount: store.repos.count) }

    private var report: FeedbackReport {
        FeedbackReport(kind: kind, message: message, email: email, includesDetails: includesDetails, details: details)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelSegments("Kind", selection: $kind, fills: true,
                          segments: FeedbackKind.allCases.map { PanelSegment($0.title, value: $0) })
            TextField("Message", text: $message, prompt: Text(kind.prompt), axis: .vertical)
                .labelsHidden()
                .lineLimit(5...10)
                .focused($messageFocused)
                .panelField()
            TextField("Email", text: $email, prompt: Text("Email, if you'd like a reply"))
                .labelsHidden()
                .textContentType(.emailAddress)
                .onSubmit(send)
                .panelField()
            PanelSwitch("Include system details", isOn: $includesDetails)
            Text(whatHappens)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                if isSending {
                    ProgressView().controlSize(.small)
                }
                Button("Send", action: send)
                    .keyboardShortcut(.defaultAction)
                    .prominentButton()
                    .disabled(!report.canSend || isSending || FeedbackSender.endpoint == nil)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { if email.isEmpty { email = savedEmail } }
        .focusesWhenShown { messageFocused = true }
        .onChange(of: message) { error = nil }
    }

    private var whatHappens: String {
        if FeedbackSender.endpoint == nil { return "This copy of Bridge was built without a feedback address." }
        if report.trimmedMessage.count > FeedbackReport.maxMessageLength {
            return "That's longer than \(FeedbackReport.maxMessageLength) characters. Shorten it a little to send it."
        }
        if report.emailLooksWrong { return "That doesn't look like an email address." }
        let base = includesDetails
            ? "Sends your message with \(FeedbackDetails.summary(details))."
            : "Sends your message only."
        return base + " Nothing about your repositories or files."
    }

    private func send() {
        let report = report
        guard report.canSend, !isSending else { return }
        isSending = true
        error = nil
        Task {
            let failure = await FeedbackSender.send(report)
            isSending = false
            if let failure {
                error = failure
            } else {
                // Kept for next time, so a tester who wants replies doesn't type it again.
                savedEmail = report.trimmedEmail
                dismiss()
                PanelNotice.shared.message = "Thanks, your feedback was sent"
            }
        }
    }
}
