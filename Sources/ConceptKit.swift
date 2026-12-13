import Foundation
import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

enum SeriesAssetKind: String, CaseIterable, Codable, Identifiable {
    case character = "Character", background = "Background", prop = "Prop or object"
    case material = "Material or costume", footage = "Reusable shot"
    case music = "Music", voice = "Voice reference", cover = "Cover reference"
    var id: String { rawValue }
    var types: [UTType] {
        switch self {
        case .footage: return [.movie]
        case .music, .voice: return [.audio]
        default: return [.image]
        }
    }
    var canBeKeyframe: Bool {
        self == .character || self == .background || self == .prop || self == .material
    }
}
struct SeriesAsset: Codable, Identifiable {
    var id = UUID()
    var label: String
    var kind: SeriesAssetKind
    var file: String
    var note = ""
    var rights = ""
    var referenceOnly: Bool? = nil
}
struct SeriesBeat: Codable, Identifiable {
    var id = UUID()
    var title: String
    var role = "Action"
    var prompt: String
}
struct SeriesKit: Codable, Identifiable {
    var id = UUID()
    var name = "Untitled Series"
    var concept = ""
    var look = ""
    var voice = ""
    var captions = ""
    var words = ""
    var cover = ""
    var cadence = ""
    var vertical = true
    var mythology = false
    var defaultMusic: UUID?
    var assets: [SeriesAsset] = []
    var beats: [SeriesBeat] = [
        .init(title: "Hook", role: "Action", prompt: "Show the central question as one visible action."),
        .init(title: "Context", role: "Wide", prompt: "Establish the subject and location in a wide shot."),
        .init(title: "Payoff", role: "Reaction", prompt: "Show the result with a clear response."),
        .init(title: "Closing", role: "Reaction", prompt: "Bring the takeaway back to the viewer.")
    ]
}
enum SeriesError: LocalizedError {
    case name, beats, missing(String), incompatible, unsafe
    var errorDescription: String? {
        switch self {
        case .name: return "Enter a name up to 80 characters."
        case .beats: return "Keep at least one storyboard beat."
        case .missing(let label): return "This Series asset is missing: " + label
        case .incompatible: return "That asset does not match this category."
        case .unsafe: return "A Series asset must be inside this project’s media library."
        }
    }
}
struct SeriesStore {
    let root: URL
    var folder: URL { root.appendingPathComponent("Series", isDirectory: true) }
    var projects: URL { root.appendingPathComponent("Projects", isDirectory: true) }
    func media(for id: UUID) -> URL {
        folder.appendingPathComponent("Media", isDirectory: true).appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
    }
    func list() throws -> [SeriesKit] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles)
            .filter { $0.pathExtension.lowercased() == "json" && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .map { try JSONDecoder().decode(SeriesKit.self, from: Data(contentsOf: $0)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    func episodes(for kit: SeriesKit) throws -> [URL] {
        guard FileManager.default.fileExists(atPath: projects.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles)
            .filter { url in
                guard url.pathExtension == "json", (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                      let data = try? Data(contentsOf: url), let p = try? JSONDecoder().decode(Project.self, from: data) else { return false }
                return p.seriesID == kit.id
            }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
    func save(_ kit: SeriesKit) throws {
        try validate(kit.name)
        guard !kit.beats.isEmpty else { throw SeriesError.beats }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try encoder().encode(kit).write(to: folder.appendingPathComponent(kit.id.uuidString.lowercased() + ".json"), options: .atomic)
    }
    func file(_ asset: SeriesAsset, in kit: SeriesKit) throws -> URL {
        let base = media(for: kit.id).standardizedFileURL.resolvingSymlinksInPath()
        guard asset.file == URL(fileURLWithPath: asset.file).lastPathComponent,
              !asset.file.contains("/"), asset.file != ".", asset.file != ".." else { throw SeriesError.unsafe }
        let file = base.appendingPathComponent(asset.file).standardizedFileURL.resolvingSymlinksInPath()
        guard file.deletingLastPathComponent().path == base.path, base.path.hasPrefix(folder.standardizedFileURL.resolvingSymlinksInPath().path + "/")
        else { throw SeriesError.unsafe }
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { throw SeriesError.missing(asset.label) }
        return file
    }
    func add(_ original: URL, kind: SeriesAssetKind, to kit: SeriesKit) throws -> SeriesAsset {
        let src = original.standardizedFileURL.resolvingSymlinksInPath()
        let values = try src.resourceValues(forKeys: [.contentTypeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let type = values.contentType, kind.types.contains(where: { type.conforms(to: $0) }) else {
            throw SeriesError.incompatible
        }
        let base = media(for: kit.id)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        guard base.resolvingSymlinksInPath().path.hasPrefix(folder.resolvingSymlinksInPath().path + "/") else {
            throw SeriesError.unsafe
        }
        var entry = SeriesAsset(label: src.deletingPathExtension().lastPathComponent, kind: kind, file: "")
        entry.file = entry.id.uuidString.lowercased() + "." + src.pathExtension.lowercased()
        try FileManager.default.copyItem(at: src, to: base.appendingPathComponent(entry.file))
        return entry
    }
    func newEpisode(_ name: String, prompt: String, from kit: SeriesKit) throws -> URL {
        let input = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = explicitName.isEmpty ? String(input.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(64)) : explicitName
        try validate(title)
        guard !kit.beats.isEmpty else { throw SeriesError.beats }
        var episode = Project()
        episode.name = title
        episode.seriesID = kit.id
        episode.seriesName = kit.name
        episode.conceptBrief = kit.concept
        episode.episodePrompt = input
        episode.seriesVisualDirection = kit.look
        episode.seriesVoiceDirection = kit.voice
        episode.seriesCaptionDirection = kit.captions
        episode.seriesWordsDirection = kit.words
        episode.seriesCoverDirection = kit.cover
        episode.cinematicMythology = kit.mythology
        episode.landscape = !kit.vertical
        episode.duckMusic = true
        episode.scenes = kit.beats.map { beat in
            var scene = Shot()
            scene.title = beat.title
            scene.shotRole = beat.role
            scene.prompt = beat.prompt
            return scene
        }
        if let a = kit.assets.first(where: { $0.id == kit.defaultMusic && $0.kind == .music }),
           !a.rights.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            episode.music = try file(a, in: kit).path
            episode.rights = a.rights
        }
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        let slug = title.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "-" }.joined()
        let suffix = episode.id.uuidString.prefix(8).lowercased()
        let url = projects.appendingPathComponent(String(slug.prefix(64)) + "-" + suffix + ".json")
        try encoder().encode(episode).write(to: url, options: .withoutOverwriting)
        return url
    }
    private func validate(_ value: String) throws {
        let title = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 80 else { throw SeriesError.name }
    }
    private func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

private final class ConceptEditorState: ObservableObject {
    @Published var kits: [SeriesKit] = []
    @Published var draft = SeriesKit()
    @Published var episodeName = ""
    @Published var episodePrompt = ""
    @Published var existing: [URL] = []
    @Published var listError = ""
}

struct SeriesPanel: View {
    @ObservedObject var studio: Studio
    @StateObject private var model = ConceptEditorState()
    private var store: SeriesStore { SeriesStore(root: studio.queue.deletingLastPathComponent()) }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading) {
                Text("Your Concepts").font(.headline)
                List {
                    ForEach(model.kits) { kit in
                        Button(kit.name) { select(kit) }
                            .buttonStyle(.plain)
                            .fontWeight(model.draft.id == kit.id ? .bold : .regular)
                    }
                }
                Button("New Concept") { select(SeriesKit()) }
                if !model.listError.isEmpty { Text(model.listError).font(.caption).foregroundStyle(.red) }
            }
            .frame(width: 190)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    guides
                    Divider()
                    library
                    Divider()
                    storyboard
                }.padding(.vertical, 2).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding().disabled(studio.busy)
        .onAppear {
            reload()
            if model.draft.name == "Untitled Series", let first = model.kits.first { select(first) }
            else { refreshEpisodes() }
        }
    }
    private var header: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("ConceptKit").font(.title2.bold())
            Text("Save one creative setup. Start a fresh Episode every time.").font(.callout)
            Text("Scheduled generation is paused.").font(.caption)
            HStack {
                TextField("Concept name", text: $model.draft.name)
                Button("Save Concept") { save() }.buttonStyle(.borderedProminent)
            }
            TextField("What should this episode be about?", text: $model.episodePrompt, axis: .vertical)
                .lineLimit(2...4).textFieldStyle(.roundedBorder)
            HStack {
                TextField("Episode title (optional)", text: $model.episodeName)
                Button("Create Episode") { createEpisode() }
                    .disabled(model.episodePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Text("Creates an editable project with this prompt and the kit’s shot plan. It does not render or publish on its own.").font(.caption)
            if !model.existing.isEmpty {
                Menu("Open Episode (\(model.existing.count))") {
                    ForEach(model.existing, id: \.self) { file in
                        Button(episodeLabel(file)) { open(file) }
                    }
                }
            }
        }
    }
    private var guides: some View {
        VStack(alignment: .leading, spacing: 8) {
            field("Concept & audience", $model.draft.concept)
            field("Visual style, colors & materials", $model.draft.look)
            field("Narration language & voice direction", $model.draft.voice)
            field("Caption language & style", $model.draft.captions)
            field("Words, glossary & storytelling rules", $model.draft.words)
            field("Cover design", $model.draft.cover)
            field("Posting cadence (plan only)", $model.draft.cadence)
            HStack {
                Toggle("Vertical Reel / Short", isOn: $model.draft.vertical)
                Toggle("Cinematic Mythology preset", isOn: $model.draft.mythology)
            }
            Text("Voice and caption notes are directions. Review every new episode and set release timing separately.").font(.caption)
            if studio.p.seriesID == model.draft.id { Button("Open draft schedule") { studio.openStage(.schedule) } }
        }
    }
    private var library: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Reusable library").font(.headline)
                Spacer()
                Menu("Add Asset") {
                    ForEach(SeriesAssetKind.allCases) { kind in Button(kind.rawValue) { add(kind) } }
                }
            }
            Text("Import approved reference images, reusable shots and rights-cleared material. References are not inserted into every video.").font(.caption)
            if model.draft.assets.isEmpty { Text("No assets yet. Add one to start your library.").font(.callout) }
            ForEach($model.draft.assets) { $item in assetRow($item) }
        }
    }
    private func assetRow(_ binding: Binding<SeriesAsset>) -> some View {
        let a = binding.wrappedValue
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(a.kind.rawValue).font(.caption.bold()).frame(minWidth: 88, alignment: .leading)
                TextField("Asset title", text: binding.label)
                Button("Preview") { preview(a) }
                if a.kind == .music {
                    Button(model.draft.defaultMusic == a.id ? "Default bed ✓" : "Use as default") {
                        model.draft.defaultMusic = model.draft.defaultMusic == a.id ? nil : a.id
                    }.disabled(a.rights.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && model.draft.defaultMusic != a.id)
                }
                if a.referenceOnly != true && studio.p.seriesID == model.draft.id && (a.kind.canBeKeyframe || a.kind == .footage || a.kind == .music || a.kind == .cover) {
                    Button(a.kind == .music ? "Use bed" : a.kind == .cover ? "Use cover" : a.kind.canBeKeyframe ? "Use as keyframe" : "Use in scene") { apply(a) }
                }
            }
            TextField("When to use it", text: binding.note)
            if a.kind == .music || a.kind == .footage {
                TextField("Rights / credit", text: binding.rights)
            }
        }.padding(.bottom, 3)
    }
    private var storyboard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Starter storyboard").font(.headline)
            Text("An Episode starts with fresh scene slots, never the previous script or footage.").font(.caption)
            ForEach($model.draft.beats) { $beat in
                HStack {
                    TextField("Beat title", text: $beat.title)
                    Picker("Shot", selection: $beat.role) {
                        ForEach(["Wide", "Action", "Reaction"], id: \.self) { Text($0) }
                    }.labelsHidden().fixedSize()
                    Button("Remove") { model.draft.beats.removeAll { $0.id == beat.id } }
                        .disabled(model.draft.beats.count <= 1)
                }
                TextField("What this shot should show", text: $beat.prompt, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
            }
            Button("Add beat") { model.draft.beats.append(SeriesBeat(title: "New beat", prompt: "")) }
        }
    }
    private func field(_ title: String, _ value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption.bold())
            TextField(title, text: value, axis: .vertical).lineLimit(1...4).textFieldStyle(.roundedBorder)
        }
    }
    private func select(_ kit: SeriesKit) {
        model.draft = kit
        model.episodeName = ""
        model.episodePrompt = ""
        refreshEpisodes()
    }
    private func reload() {
        do { model.kits = try store.list(); model.listError = "" }
        catch { model.listError = error.localizedDescription }
    }
    private func refreshEpisodes() { model.existing = (try? store.episodes(for: model.draft)) ?? [] }
    private func episodeLabel(_ file: URL) -> String {
        if let data = try? Data(contentsOf: file), let p = try? JSONDecoder().decode(Project.self, from: data) { return p.name }
        return file.deletingPathExtension().lastPathComponent
    }
    private func save() {
        do { try store.save(model.draft); reload(); studio.message = "Saved Series: " + model.draft.name }
        catch { studio.message = error.localizedDescription }
    }
    private func createEpisode() {
        do { try store.save(model.draft); let file = try store.newEpisode(model.episodeName, prompt: model.episodePrompt, from: model.draft); open(file); reload(); refreshEpisodes() }
        catch { studio.message = error.localizedDescription }
    }
    private func open(_ file: URL) {
        let previous = (studio.p.id, studio.p.scenes[studio.index].id)
        studio.load(file)
        if studio.projectURL == file { studio.returnScene = previous; studio.openStage(.scenes) }
    }
    private func add(_ kind: SeriesAssetKind) {
        guard let src = studio.choose(kind.types) else { return }
        do {
            try store.save(model.draft) // Validate before copying a new media file.
            let a = try store.add(src, kind: kind, to: model.draft)
            model.draft.assets.append(a); try store.save(model.draft); reload()
            studio.message = "Added " + a.label + " to the Series."
        } catch { studio.message = error.localizedDescription }
    }
    private func preview(_ a: SeriesAsset) {
        do {
            let file = try store.file(a, in: model.draft)
            if a.kind == .footage { studio.openMovie(file.path) }
            else if let safe = LocalReview.file(file.path, types: ["png","jpg","jpeg","webp","heic","wav","mp3","m4a","aiff"]) {
                NSWorkspace.shared.open(safe)
            } else { studio.message = "Select a supported local media file." }
        }
        catch { studio.message = error.localizedDescription }
    }
    private func apply(_ a: SeriesAsset) {
        guard a.referenceOnly != true, studio.p.seriesID == model.draft.id else { return }
        do {
            let file = try store.file(a, in: model.draft).path
            if a.kind.canBeKeyframe { studio.p.scenes[studio.index].setManualReference(file) }
            else if a.kind == .footage { studio.p.scenes[studio.index].video = file }
            else if a.kind == .cover { studio.p.cover = file }
            else if a.kind == .music, !a.rights.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                studio.p.music = file; studio.p.rights = a.rights
            } else if a.kind == .music { studio.message = "Add a music rights note before using the track."; return }
            studio.message = "Added " + a.label + " to this Episode. Save the Episode to keep it."
            studio.openStage(.scenes)
        } catch { studio.message = error.localizedDescription }
    }
}
