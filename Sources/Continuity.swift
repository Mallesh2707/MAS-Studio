import Foundation
import SwiftUI
import AppKit

struct ContinuityFailure: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}

// Optional on Shot so existing project JSON remains readable.
struct ContinuityReference: Codable, Equatable, Sendable {
    let sourceSceneID: UUID
    let sourceVideo: String
    let sourceSHA256: String
    let frameIndex: Int
    let frameCount: Int
    let imageSHA256: String

    // Independent of the unique PNG storage path and render seed.
    var signature: String {
        "continuity-v1|\(sourceSceneID.uuidString)|\(sourceSHA256)|\(frameIndex)|\(imageSHA256)"
    }

    func isAdjacent(to shot: Shot, in project: Project) -> Bool {
        guard let i = project.scenes.firstIndex(where: { $0.id == shot.id }), i > 0,
              project.scenes[i-1].id == sourceSceneID,
              let source = LocalReview.file(project.scenes[i-1].video, types: ["mp4", "mov", "m4v"])
        else { return false }
        return source.path == sourceVideo
    }

    func isCurrent(for shot: Shot, in project: Project) -> Bool {
        guard frameIndex >= 0, frameIndex < frameCount, isAdjacent(to: shot, in: project),
              let image = LocalReview.file(shot.image, types: ["png"])
        else { return false }
        return FileDigest.sha256(sourceVideo) == sourceSHA256 &&
            FileDigest.sha256(image.path) == imageSHA256
    }
}

extension Shot {
    mutating func setManualReference(_ path: String) {
        image = path
        continuityReference = nil
    }
}

// Scan bounded-memory luma samples; extract the chosen frame at its original
// display resolution. Reject frames with >=98% of samples <=24 (8-bit gray).
// This is a black-frame heuristic, not a creative quality verdict.
struct ContinuityFrameScan {
    static let bytes = 64 * 64
    private(set) var frameCount = 0
    private(set) var lastUsable: Int?

    mutating func consider(_ pixels: Data) throws {
        guard pixels.count == Self.bytes else { throw ContinuityFailure("Incomplete decoded frame.") }
        let dark = pixels.reduce(0) { $0 + ($1 <= 24 ? 1 : 0) }
        if dark * 100 < Self.bytes * 98 { lastUsable = frameCount }
        frameCount += 1
    }
}

struct ContinuityCapture: Sendable {
    let png: Data
    let sourcePath: String
    let sourceDigest: String
    let frameIndex: Int
    let frameCount: Int
}

enum ContinuityExtractor {
    private static let pngMagic = Data([137, 80, 78, 71, 13, 10, 26, 10])

    private static func run<T>(_ executable: URL, _ arguments: [String],
                               read: (FileHandle) throws -> T) throws -> T {
        try Task.checkCancellation()
        let proc = Process(), pipe = Pipe()
        proc.executableURL = executable
        proc.arguments = arguments
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        defer {
            // Release the read end before waiting on a cancelled writer.
            try? pipe.fileHandleForReading.close()
            if proc.isRunning { proc.terminate(); proc.waitUntilExit() }
        }
        let value = try read(pipe.fileHandleForReading)
        proc.waitUntilExit()
        try Task.checkCancellation()
        guard proc.terminationStatus == 0 else {
            throw ContinuityFailure("FFmpeg could not decode the local footage completely.")
        }
        return value
    }

    static func capture(_ path: String, expectedDigest: String? = nil,
                        ffmpeg: URL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")) throws -> ContinuityCapture {
        guard let source = LocalReview.file(path, types: ["mp4", "mov", "m4v"]),
              let digest = FileDigest.sha256(source.path) else {
            throw ContinuityFailure("Select readable local MP4, MOV or M4V footage in the previous scene.")
        }
        guard expectedDigest == nil || expectedDigest == digest else {
            throw ContinuityFailure("The selected take changed since generation. Review the original file.")
        }
        guard FileManager.default.isExecutableFile(atPath: ffmpeg.path) else {
            throw ContinuityFailure("Install the existing Homebrew FFmpeg dependency before extracting a reference.")
        }
        // Force the local ISO demuxer and file-only input protocol; capital V
        // excludes attached cover art. Never invoke the rendering engine.
        let input = ["-v", "error", "-xerror", "-nostdin", "-threads", "2",
                     "-filter_threads", "1", "-protocol_whitelist", "file", "-f", "mov",
                     "-i", source.path, "-map", "0:V:0", "-an", "-sn", "-dn"]
        let scan = try run(ffmpeg, input + [
            "-vf", "scale=64:64:flags=area,format=gray", "-fps_mode", "passthrough",
            "-pix_fmt", "gray", "-c:v", "rawvideo", "-threads", "1", "-f", "rawvideo", "pipe:1"
        ]) { handle -> ContinuityFrameScan in
            var scan = ContinuityFrameScan()
            while true {
                try Task.checkCancellation()
                var frame = Data()
                while frame.count < ContinuityFrameScan.bytes {
                    guard let part = try handle.read(upToCount: ContinuityFrameScan.bytes - frame.count),
                          !part.isEmpty else { break }
                    frame.append(part)
                }
                if frame.isEmpty { return scan }
                try scan.consider(frame)
            }
        }
        guard let last = scan.lastUsable else {
            throw ContinuityFailure("No usable non-black video frame was decoded.")
        }
        // Use the decoded index, not duration or a constant-fps assumption.
        let png = try run(ffmpeg, input + [
            "-vf", "select=eq(n\\,\(last))", "-fps_mode", "passthrough",
            "-frames:v", "1", "-c:v", "png", "-threads", "1", "-f", "image2pipe", "pipe:1"
        ]) { try $0.readToEnd() ?? Data() }
        guard png.starts(with: pngMagic), FileDigest.sha256(source.path) == digest else {
            throw ContinuityFailure("The source changed or the final PNG could not be extracted.")
        }
        try Task.checkCancellation()
        return ContinuityCapture(png: png, sourcePath: source.path, sourceDigest: digest,
                                 frameIndex: last, frameCount: scan.frameCount)
    }
}

// Snapshot stable identities before decoding off the main thread.
struct ContinuityRequest: Sendable {
    let projectID, sourceID, targetID: UUID
    let sourceVideo, previousImage, previousVideo: String
    let previousReference: ContinuityReference?

    init(project: Project, targetIndex: Int) throws {
        guard project.scenes.indices.contains(targetIndex), targetIndex > 0 else {
            throw ContinuityFailure("The first scene has no preceding shot.")
        }
        let source = project.scenes[targetIndex-1], target = project.scenes[targetIndex]
        guard source.id != target.id else {
            throw ContinuityFailure("The preceding scene and target must have distinct scene IDs.")
        }
        guard !source.video.isEmpty else {
            throw ContinuityFailure("Assign and review footage in the preceding scene first.")
        }
        projectID = project.id
        sourceID = source.id
        targetID = target.id
        sourceVideo = source.video
        previousImage = target.image
        previousVideo = target.video
        previousReference = target.continuityReference
    }

    func expectedDigest(in history: [GenerationRecord]) throws -> String? {
        let canonical = URL(fileURLWithPath: sourceVideo).standardizedFileURL.resolvingSymlinksInPath().path
        if let record = history.first(where: { item in
            guard item.projectID == projectID, item.sceneID == sourceID, let path = item.outputPath else { return false }
            return URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path == canonical
        }) {
            guard record.state == "Finished", let digest = record.digest else {
                throw ContinuityFailure("The assigned generated take has no verified completed checksum.")
            }
            return digest
        }
        // Imported or legacy assigned footage: explicit human approval plus
        // a fresh checksum, rather than assuming a generation receipt exists.
        return nil
    }

    func attach(_ capture: ContinuityCapture, to project: inout Project, directory: URL) throws {
        guard project.id == projectID, let i = project.scenes.firstIndex(where: { $0.id == targetID }), i > 0,
              project.scenes[i-1].id == sourceID, project.scenes[i-1].video == sourceVideo,
              project.scenes[i].image == previousImage, project.scenes[i].video == previousVideo,
              project.scenes[i].continuityReference == previousReference,
              let source = LocalReview.file(sourceVideo, types: ["mp4", "mov", "m4v"]),
              source.path == capture.sourcePath, FileDigest.sha256(source.path) == capture.sourceDigest,
              capture.frameIndex >= 0, capture.frameIndex < capture.frameCount
        else { throw ContinuityFailure("The project, preceding take or target reference changed. Nothing was attached.") }
        let folder = directory.appendingPathComponent("ContinuityReferences", isDirectory: true)
            .appendingPathComponent(projectID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let png = folder.appendingPathComponent("\(targetID.uuidString)-\(UUID().uuidString).png")
        try capture.png.write(to: png, options: .withoutOverwriting)
        guard let digest = FileDigest.sha256(png.path) else {
            // This file was exclusively created by this request; never delete an older reference.
            try? FileManager.default.removeItem(at: png)
            throw ContinuityFailure("Could not verify the new reference PNG.")
        }
        project.scenes[i].image = png.path
        project.scenes[i].continuityReference = ContinuityReference(
            sourceSceneID: sourceID, sourceVideo: source.path, sourceSHA256: capture.sourceDigest,
            frameIndex: capture.frameIndex, frameCount: capture.frameCount, imageSHA256: digest)
    }
}

extension Studio {
    func takeMatchesContinuity(_ item: GenerationRecord) -> Bool {
        guard p.scenes.indices.contains(index) else { return false }
        guard let reference = p.scenes[index].continuityReference else { return true }
        return item.continuitySignature == reference.signature
    }

    func attachPreviousFrame() {
        guard !busy, batch == nil else { return }
        guard historyOK else { message = "Repair generation history before verifying an assigned take."; return }
        do {
            let request = try ContinuityRequest(project: p, targetIndex: index)
            let expected = try request.expectedDigest(in: history)
            let alert = NSAlert()
            alert.messageText = "Use the preceding shot's approved final frame?"
            alert.informativeText = "Confirm you have reviewed the assigned preceding footage. MAS Studio will extract its last usable frame locally. " +
                (request.previousImage.isEmpty ? "" : "This replaces the current reference in this project; its file will be kept. ") +
                "Existing assigned footage and takes remain unchanged. No rendering starts."
            alert.addButton(withTitle: "Approved · extract reference")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            busy = true
            stopped = false
            message = "Finding the last usable frame locally…"
            let work = Task.detached(priority: .utility) {
                try ContinuityExtractor.capture(request.sourceVideo, expectedDigest: expected)
            }
            continuityTask = work
            Task {
                defer {
                    busy = false
                    continuityTask = nil
                    if stopped { message = "Reference extraction cancelled. Existing media is unchanged." }
                }
                do {
                    let capture = try await work.value
                    guard !stopped else { return }
                    try request.attach(capture, to: &p, directory: queue.deletingLastPathComponent())
                    message = "Attached frame \(capture.frameIndex + 1) of \(capture.frameCount). Review the image and save the project."
                } catch { message = error.localizedDescription }
            }
        } catch { message = error.localizedDescription }
    }
}

struct ContinuityPanel: View {
    @ObservedObject var studio: Studio
    var body: some View {
        let shot = studio.p.scenes[studio.index]
        VStack(alignment: .leading, spacing: 6) {
            Button("Use previous final frame…") { studio.attachPreviousFrame() }
                .disabled(studio.busy || studio.index == 0 || (studio.index > 0 && studio.p.scenes[studio.index-1].video.isEmpty))
                .help("Extract the last non-black frame of the preceding assigned, reviewed clip. No generation.")
            if let link = shot.continuityReference {
                Label("Continuity · frame \(link.frameIndex+1) of \(link.frameCount)", systemImage: "link").font(.caption)
                if !link.isAdjacent(to: shot, in: studio.p) {
                    Text("Preceding shot changed. Reattach or clear before generating.").font(.caption).foregroundStyle(.orange)
                }
                if let url = LocalReview.file(shot.image, types: ["png"]), let image = NSImage(contentsOf: url) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).frame(maxHeight: 126)
                        .accessibilityLabel("Extracted continuity reference")
                    Button("Open reference") { NSWorkspace.shared.open(url) }
                } else {
                    Text("Reference PNG missing. Reattach or clear.").font(.caption).foregroundStyle(.orange)
                }
                Text("Check faces, jewellery, props and pose; checksums are verified before rendering. Save to keep the link.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Uses the preceding assigned clip, not the latest unselected take.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
