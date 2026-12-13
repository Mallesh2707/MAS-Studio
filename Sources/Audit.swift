import SwiftUI
import AppKit
import Combine

struct AuditCheck: Decodable {
    let label: String
    let passed: Bool
    let detail: String
}

struct AuditReport: Decodable {
    let checks: [AuditCheck]?
    let opening: [String]?
    let fingerprint: String?
    let error: String?

    var hold: String {
        guard let fingerprint else { return "" }
        return UserDefaults.standard.string(forKey: "release-hold." + fingerprint) ?? ""
    }

    func status(reviewed: Int, hold: String) -> String {
        guard error == nil, let checks, !checks.isEmpty,
              checks.allSatisfy(\.passed) else { return "Needs technical fixes" }
        if !hold.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Creative hold" }
        return reviewed == AuditPanel.questions.count ? "Ready for publication review" : "Manual review pending"
    }

    static func read(_ url: URL) throws -> AuditReport {
        let task = Process(), output = Pipe()
        task.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/python3.13")
        task.arguments = ["-I","-B",resources.appendingPathComponent("Sources/audit.py").path, url.path]
        task.standardOutput = output
        try task.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return try JSONDecoder().decode(Self.self, from: data)
    }
}

struct AuditPanel: View {
    static let questions = [
        "Muted at 0–3 s, I can state who wants what in one sentence.",
        "I can point to the first visible action and the other character’s reaction.",
        "Characters and locations stay consistent across the cuts.",
        "The ending answers the premise and agrees with the story source.",
        "The deep Hindi voice remains continuous and intelligible above the score.",
        "The exact English keyword lands on its Hindi beat and stays inside the mobile-safe area.",
        "The chosen preview frame clearly shows the intended subject at phone size.",
        "The royal cover matches the episode and approved top ornament.",
        "I verified the rights for the visuals and the music score.",
        "I checked the platform’s upload settings and enabled any required AI disclosure, even if the video already includes an AI note."
    ]
    @StateObject private var m = AuditModel()
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Button("Choose MP4 to audit…") {
                    let picker = NSOpenPanel()
                    picker.allowedContentTypes = [.mpeg4Movie]
                    if picker.runModal() == .OK, let file = picker.url { m.start(file) }
                }.disabled(m.busy)
                if let url = m.url {
                    Text(url.path).font(.caption).textSelection(.enabled)
                    Button("Open selected movie") {
                        guard let movie = LocalReview.movie(url.path) else {
                            m.error = "Choose a readable local video file."
                            return
                        }
                        if !NSWorkspace.shared.open(movie) { m.error = "macOS could not open this movie." }
                    }
                }
                if m.busy { ProgressView("Checking file and decoding media…") }
                if !m.error.isEmpty { Text(m.error) }
                if let report = m.report {
                    Text(report.status(reviewed: m.reviewed.count, hold: m.hold)).font(.headline)
                    if let issue = report.error { Text(issue) }
                    ForEach(report.checks ?? [], id: \.label) { check in
                        Text("\(check.passed ? "Pass" : "Fix") · \(check.label) · \(check.detail)")
                    }
                    Divider()
                    Text("Opening evidence · first three seconds").font(.headline)
                    ForEach(report.opening ?? [], id: \.self) { Text($0) }
                    Text("Watch muted first. If the premise is unclear, move the first legible action ahead of exposition.").font(.caption)
                    Divider()
                    if let hash = report.fingerprint {
                        Text("Creative hold").font(.headline)
                        TextField("What needs to change? Add a timestamp if useful.", text: Binding(get: { m.hold }, set: { note in
                            m.hold = note
                            UserDefaults.standard.set(note, forKey: "release-hold." + hash)
                        })).textFieldStyle(.roundedBorder)
                        Text("A note holds this exact export. Clear it after verifying the fix.").font(.caption)
                    }
                    Text("Human review").font(.headline)
                    ForEach(Self.questions.indices, id: \.self) { i in
                        Toggle(Self.questions[i], isOn: Binding(get: { m.reviewed.contains(i) }, set: { value in
                            if value { m.reviewed.insert(i) } else { m.reviewed.remove(i) }
                        }))
                    }
                    if let hash = report.fingerprint {
                        ExperimentCard(hash: hash).id(hash)
                    }
                    Text("Readiness covers this file and your review. Audience reach depends on viewer response.").font(.caption)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding()
        }.onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            if let url = m.url, m.report != nil, AuditModel.FileStamp(url) != m.signature {
                m.report = nil
                m.reviewed.removeAll()
                m.error = "The selected file changed. Choose it again to review this version."
            }
        }
    }
}

@MainActor final class AuditModel: ObservableObject {
    @Published var url: URL?
    @Published var report: AuditReport?
    @Published var hold = ""
    @Published var reviewed = Set<Int>()
    @Published var busy = false
    @Published var error = ""
    @Published var signature: FileStamp?
    struct FileStamp: Equatable {
        let size: Int?
        let modified: Date?
        let inode: UInt64?
        init?(_ url: URL) {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
            size = attrs[.size] as? Int
            modified = attrs[.modificationDate] as? Date
            inode = attrs[.systemFileNumber] as? UInt64
        }
    }
    func start(_ file: URL) {
        url = file
        report = nil
        reviewed.removeAll()
        busy = true
        error = ""
        signature = FileStamp(file)
        Task {
            do {
                let result = try await Task.detached { try AuditReport.read(file) }.value
                if FileStamp(file) == signature { hold = result.hold; report = result }
                else { error = "The file changed. Run the audit again." }
            } catch { self.error = error.localizedDescription }
            busy = false
        }
    }
}

struct ExperimentCard: View {
    let hash: String
    private func field(_ key: String, _ hint: String) -> some View {
        TextField(hint, text: Binding(get: { values.fields[key] ?? "" }, set: {
            values.fields[key] = $0
            UserDefaults.standard.set(values.fields, forKey: "growth-experiment." + hash)
        })).textFieldStyle(.roundedBorder)
    }
    @StateObject private var values = ExperimentValues()
    var body: some View {
        DisclosureGroup("Optional follow-up experiment") {
            VStack(alignment: .leading) {
                field("change", "Name one change to test, e.g. show the reaction first")
                field("reference", "Comparison episode or cut")
                Text("Enter observations at the same age after publication. Leave unavailable metrics blank.").font(.caption)
                ForEach(["YouTube Shorts", "Instagram Reels"], id: \.self) { platform in
                    Text(platform).font(.headline)
                    ForEach(platform == "YouTube Shorts" ?
                            ["Chose to view (%)", "Engaged views", "Average percentage viewed"] :
                            ["Average watch time (s)", "Shares per reach (%)", "Follows per reach (%)"], id: \.self) { metric in
                        HStack {
                            Text(metric).frame(width: 190, alignment: .leading)
                            ForEach(["24 h", "48 h"], id: \.self) { age in
                                field(platform + metric + age, age)
                            }
                        }
                    }
                }
            }.padding().onAppear {
                values.fields = UserDefaults.standard.dictionary(forKey: "growth-experiment." + hash) as? [String:String] ?? [:]
            }
        }
    }
}

final class ExperimentValues: ObservableObject {
    @Published var fields = [String:String]()
}
