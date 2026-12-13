import SwiftUI

struct GenerationRecord: Identifiable, Codable {
    let id: UUID
    let projectID: UUID
    let sceneID: UUID?
    let projectName: String
    let originalNumber: Int
    let operation: String
    let started: Date
    var ended: Date?
    var state = "Running"
    var note = ""
    var savedProject: URL?
    var shotKey: String?
    var outputPath: String?
    var draftFingerprint: String?
    var continuitySignature: String?
    var recipe: RenderSettings?
    var digest: String?
}

extension Studio {
    func addRecord(_ record: GenerationRecord) {
        history.insert(record, at: 0)
        persistHistory()
    }

    func finishRecord(_ id: UUID, _ success: Bool) {
        guard let i = history.firstIndex(where: { $0.id == id }) else { return }
        history[i].state = success ? "Finished" : (stopped ? "Cancelled" : "Failed")
        history[i].ended = Date()
        history[i].note = message
        persistHistory()
    }

    func persistHistory() {
        do { try JSONEncoder().encode(history).write(to: historyFile, options: .atomic); historyOK=true }
        catch { historyOK=false; message = "Could not save generation history: " + error.localizedDescription }
    }

    func navigate(projectID: UUID, sceneID: UUID, saved: URL?, snapshot: Project? = nil) {
        guard batch == nil else { message = "Cancel the draft sequence before switching projects."; return }
        if projectID != p.id {
            if busy && !history.contains(where: { $0.state == "Running" && $0.sceneID != nil }) {
                message = "Finish the current export or voice operation before switching projects."; return
            }
            let candidate: (Project, URL?)?
            if let draft = parked[projectID] { candidate = draft }
            else if let saved, let data = try? Data(contentsOf: saved),
                    let loaded = try? JSONDecoder().decode(Project.self, from: data), loaded.id == projectID {
                candidate = (loaded, saved)
            } else if let snapshot, snapshot.id == projectID { candidate = (snapshot, nil) }
            else { message = "Open the original project to locate this scene."; return }
            guard let candidate, candidate.0.scenes.contains(where: { $0.id == sceneID }) else {
                message = "This scene is no longer in its project."; return
            }
            parked[p.id] = (p, projectURL)
            returnScene = (p.id, p.scenes[index].id)
            p = candidate.0
            projectURL = candidate.1
        }
        guard let target = p.scenes.firstIndex(where: { $0.id == sceneID }) else {
            message = "This scene is no longer in its project."; return
        }
        index = target
        lastMovie = nil
        tab = "Scenes"
    }

    func jump(_ record: GenerationRecord) {
        guard let sceneID = record.sceneID else { return }
        navigate(projectID: record.projectID, sceneID: sceneID, saved: record.savedProject,
                 snapshot: jobs.first(where: { $0.id == record.id })?.project)
    }
}

enum GenerationFilter: String, CaseIterable {
    case all = "All", active = "Active", attention = "Needs attention"

    func includes(_ state: String) -> Bool {
        switch self {
        case .all: return true
        case .active: return state == "Queued" || state == "Running"
        case .attention: return state == "Failed" || state == "Interrupted"
        }
    }

    var emptyMessage: String {
        switch self {
        case .all: return "Start a motion diagnostic or full shot in Scenes, or queue a scene in Schedule."
        case .active: return "No jobs are queued or running."
        case .attention: return "No jobs have failed or been interrupted."
        }
    }
}

private final class GenerationSelection: ObservableObject {
    @Published var filter: GenerationFilter = .all
}

struct GenerationPanel: View {
    @StateObject private var selection = GenerationSelection()
    @ObservedObject var studio: Studio
    func row(_ project: String, _ number: Int?, _ operation: String, _ state: String,
             _ detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(project).bold()
                    Text(number.map { "Scene \($0) · " + operation } ?? operation)
                    Spacer()
                    Text(state)
                }
                Text(detail).font(.caption)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    var body: some View {
        let queued = studio.jobs.filter { $0.status == "Draft" }
        let states = queued.map { _ in "Queued" } + studio.history.map(\.state)
        let filter = selection.filter
        VStack {
            Picker("Generation status", selection: $selection.filter) {
                ForEach(GenerationFilter.allCases, id: \.self) { option in
                    Text("\(option.rawValue) (\(states.filter(option.includes).count))").tag(option)
                }
            }.pickerStyle(.segmented).padding(.horizontal)
            List {
                ForEach(filter.includes("Queued") ? queued : []) { job in
                    let number = (job.project.scenes.firstIndex { $0.id == job.shot.id } ?? 0) + 1
                    row(job.project.name, number, "Scheduled full shot", "Queued", job.date.formatted()) {
                        studio.navigate(projectID: job.project.id, sceneID: job.shot.id, saved: nil, snapshot: job.project)
                    }
                }
                ForEach(studio.history.filter { filter.includes($0.state) }) { record in
                    let current = studio.p.id == record.projectID ? studio.p.scenes.firstIndex { $0.id == record.sceneID } : nil
                    TimelineView(.periodic(from: .now, by: 1)) { tick in
                        let seconds = Int((record.ended ?? tick.date).timeIntervalSince(record.started))
                        row(record.projectName, record.sceneID == nil ? nil : current.map { $0 + 1 } ?? record.originalNumber,
                            (record.shotKey.map { $0 + " · " } ?? "") + record.operation, record.state, record.state == "Interrupted" ? record.note : "\(max(0,seconds)) s · " + record.note) { studio.jump(record) }.disabled(record.sceneID == nil)
                    }
                    if record.state == "Finished", let path = record.outputPath {
                        HStack {
                            Button("Open movie") { studio.openMovie(path) }
                            if record.sceneID == studio.p.scenes[studio.index].id && record.projectID == studio.p.id {
                                Button("Use in scene") { studio.assign(record) }.disabled(studio.busy || !studio.takeMatchesContinuity(record))
                                if !studio.takeMatchesContinuity(record) {
                                    Text("Different continuity reference").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            if let recipe=record.recipe {
                                Text(recipe.title + " · seed " + String(recipe.seed)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if !states.contains(where: filter.includes) {
                    Text(filter.emptyMessage)
                }
            }
        }
    }
}
