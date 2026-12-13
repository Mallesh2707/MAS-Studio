import Foundation
import SwiftUI
import Combine

struct HomeProject: Identifiable {
    let url: URL
    let name: String
    let series: String?
    let modified: Date
    let shots: Int
    let ready: Int
    var id: URL { url }
}

struct HomeSnapshot {
    var kits: [SeriesKit] = []
    var recent: [HomeProject] = []
    var note = ""
    static func read(_ root: URL) -> Self {
        let store = SeriesStore(root: root)
        var snapshot = Self()
        do { snapshot.kits = try store.list() }
        catch { snapshot.note = "Some saved concepts could not be opened." }
        let fields: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: store.projects, includingPropertiesForKeys: Array(fields), options: .skipsHiddenFiles)) ?? []
        let dated = files.compactMap { u -> (URL, Date)? in
            guard u.pathExtension.lowercased() == "json",
                  let values = try? u.resourceValues(forKeys: fields), values.isRegularFile == true
            else { return nil }
            return (u, values.contentModificationDate ?? .distantPast)
        }.sorted { left, right in left.1 == right.1 ? left.0.lastPathComponent < right.0.lastPathComponent : left.1 > right.1 }
        for (url, date) in dated {
            guard snapshot.recent.count < 6 else { break }
            guard let data = try? Data(contentsOf: url), let p = try? JSONDecoder().decode(Project.self, from: data), !p.scenes.isEmpty else { continue }
            snapshot.recent.append(HomeProject(url: url, name: p.name, series: p.seriesName, modified: date,
                                               shots: p.scenes.count, ready: p.scenes.filter { !$0.video.isEmpty }.count))
        }
        return snapshot
    }
}

private final class HomeModel: ObservableObject {
    @Published var snapshot = HomeSnapshot()
}

struct HomePanel: View {
    @ObservedObject var studio: Studio
    @StateObject private var view = HomeModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                top
                HStack(alignment: .top, spacing: 12) {
                    card("ConceptKit", icon: "square.stack") {
                        Text(view.snapshot.kits.isEmpty ? "Build a reusable setup for your next video." : "\(view.snapshot.kits.count) saved concept\(view.snapshot.kits.count == 1 ? "" : "s")")
                        Button("Browse Concepts") { studio.tab = "ConceptKit" }
                    }
                    card("Generation", icon: "sparkles.rectangle.stack") {
                        Text(generationSummary)
                        Button("View Generation") { studio.openStage(.generation) }
                    }
                    card("Draft schedule", icon: "calendar") {
                        Text(scheduleSummary)
                        Button("Open Schedule") { studio.openStage(.schedule) }
                    }
                }
                recent
                footer
            }
            .padding(18).frame(maxWidth: 1060, alignment: .leading)
        }
        .onAppear { refresh() }
    }

    private var top: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Label("MagicAstra Studio", systemImage: "film.stack")
                    .font(.title.bold())
                Text("Home").font(.headline)
                Text("Start with an idea, bring your episodes to life, and review before release.").foregroundStyle(.secondary)
                HStack {
                    Button("Start from a Concept") { studio.tab = "ConceptKit" }.buttonStyle(.borderedProminent)
                    Button("Open Project…") {
                        if let location = studio.choose([.json]) { open(location) }
                    }.disabled(studio.busy)
                }.padding(.top, 4)
            }
            Spacer()
            Button { refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
        }
    }
    private var recent: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Recent projects").font(.title3.bold())
                Spacer()
                if studio.projectURL != nil || studio.p.name != "Untitled Reel" {
                    Button("Continue \(studio.p.name)") { studio.openStage(.scenes) }.lineLimit(1)
                }
            }
            if view.snapshot.recent.isEmpty {
                Text("No saved projects yet. Create an episode from a ConceptKit or open a project.").foregroundStyle(.secondary)
            }
            ForEach(view.snapshot.recent) { item in
                Button { open(item.url) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.name).font(.headline)
                            Text([item.series, "\(item.ready)/\(item.shots) scenes with footage", item.modified.formatted(date: .abbreviated, time: .shortened)].compactMap { $0 }.joined(separator: " · ")).font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").accessibilityHidden(true)
                    }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
                }.buttonStyle(.plain).disabled(studio.busy).accessibilityHint("Open this saved project in Scenes.")
            }
        }
    }
    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !view.snapshot.note.isEmpty { Text(view.snapshot.note).foregroundStyle(.orange) }
            Label("Local workspace. Review the exact exported video before posting.", systemImage: "lock.shield")
            Text("Scheduled generation is paused.").font(.caption)
        }.font(.caption).foregroundStyle(.secondary)
    }
    private var generationSummary: String {
        let running = studio.history.filter { $0.state == "Running" }.count
        let queued = studio.jobs.filter { $0.status == "Draft" }.count
        let ready = studio.history.filter { $0.state == "Finished" }.count
        return "\(running) running · \(queued) queued · \(ready) finished in this app"
    }
    private var scheduleSummary: String {
        let due = studio.jobs.filter { $0.status == "Draft" }.map(\.date).min()
        return due.map { "Next local draft: " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "No local drafts scheduled. Posting is disconnected."
    }
    private func card<Content: View>(_ title: String, icon: String, @ViewBuilder body: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.headline)
            body()
        }.padding(12).frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
    private func refresh() {
        view.snapshot = HomeSnapshot.read(studio.queue.deletingLastPathComponent())
    }
    private func open(_ location: URL) {
        if studio.projectURL == location {
            studio.openStage(.scenes)
            return
        }
        let previous = (studio.p.id, studio.p.scenes[studio.index].id)
        studio.load(location)
        if studio.projectURL == location { studio.returnScene = previous; studio.openStage(.scenes) }
    }
}
