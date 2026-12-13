import Foundation
import AppKit

enum ContinuityTest {
    private static func require(_ condition: @autoclosure () -> Bool, _ name: String) throws {
        guard condition() else { throw ContinuityFailure("FAIL · " + name) }
        print("PASS · " + name)
    }

    private static func rejects(_ name: String, _ action: () throws -> Void) throws {
        do { try action() } catch { print("PASS · " + name); return }
        throw ContinuityFailure("FAIL · " + name)
    }

    @MainActor static func check(_ path: String) throws {
        var scan = ContinuityFrameScan()
        let black = Data(repeating: 0, count: ContinuityFrameScan.bytes)
        let bright = Data(repeating: 100, count: ContinuityFrameScan.bytes)
        try scan.consider(black)
        try require(scan.lastUsable == nil, "all-black frame rejected")
        try scan.consider(bright)
        try scan.consider(black)
        try scan.consider(Data(repeating: 24, count: ContinuityFrameScan.bytes))
        try require(scan.lastUsable == 1 && scan.frameCount == 4, "trailing black and near-black frames skipped")
        try scan.consider(bright)
        try require(scan.lastUsable == 4, "usable last frame selected")
        try rejects("incomplete frame rejected") { try scan.consider(Data([1])) }

        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let clip = temp.appendingPathComponent("source.mp4")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: clip)
        guard let digest = FileDigest.sha256(clip.path), let originalDigest = FileDigest.sha256(path) else {
            throw ContinuityFailure("Cannot read fixture")
        }
        try rejects("remote path rejected") { _ = try ContinuityExtractor.capture("https://example.invalid/movie.mp4") }
        try rejects("wrong expected checksum rejected") { _ = try ContinuityExtractor.capture(clip.path, expectedDigest: "incorrect") }
        try rejects("missing decoder rejected") { _ = try ContinuityExtractor.capture(clip.path, ffmpeg: temp.appendingPathComponent("missing")) }
        let invalid = temp.appendingPathComponent("invalid.mp4")
        try Data([1,2,3]).write(to: invalid)
        try rejects("invalid local movie rejected") { _ = try ContinuityExtractor.capture(invalid.path) }
        let capture = try ContinuityExtractor.capture(clip.path, expectedDigest: digest)
        try require(capture.frameIndex >= 0 && capture.frameIndex < capture.frameCount &&
                    NSBitmapImageRep(data: capture.png) != nil, "real local MP4 decoded into readable PNG")
        let second = try ContinuityExtractor.capture(clip.path, expectedDigest: digest)
        try require(second.png == capture.png && second.frameIndex == capture.frameIndex &&
                    second.frameCount == capture.frameCount, "repeat decode returns the same frame")
        let alternate = temp.appendingPathComponent("alternate.mp4")
        try FileManager.default.copyItem(at: clip, to: alternate)
        let manual = temp.appendingPathComponent("manual.png")
        try capture.png.write(to: manual)

        var project = Project()
        var source = Shot(), target = Shot()
        source.video = clip.path
        target.prompt = "Continue the reaction"
        target.image = manual.path
        target.video = alternate.path
        project.scenes = [source, target]
        let oldJSON = try JSONEncoder().encode(project)
        let legacy = try JSONDecoder().decode(Project.self, from: oldJSON)
        try require(legacy.scenes[1].continuityReference == nil, "legacy project JSON decodes without continuity")
        let oldFingerprint = LocalReview.fingerprint(target, project)
        try rejects("first scene rejected") { _ = try ContinuityRequest(project: project, targetIndex: 0) }
        var empty = project
        empty.scenes[0].video = ""
        try rejects("missing assigned footage rejected") { _ = try ContinuityRequest(project: empty, targetIndex: 1) }

        let request = try ContinuityRequest(project: project, targetIndex: 1)
        var record = GenerationRecord(id: UUID(), projectID: project.id, sceneID: source.id,
            projectName: project.name, originalNumber: 1, operation: "Motion draft", started: Date())
        record.outputPath = clip.path
        record.digest = digest
        record.state = "Finished"
        let expected = try request.expectedDigest(in: [record])
        try require(expected == digest, "assigned completed take receipt used")
        var latest = record
        latest.outputPath = alternate.path
        latest.digest = "wrong"
        let selected = try request.expectedDigest(in: [latest, record])
        try require(selected == digest, "latest unselected take ignored")
        let legacyRecord = try JSONDecoder().decode(GenerationRecord.self, from: JSONEncoder().encode(record))
        try require(legacyRecord.continuitySignature == nil, "legacy generation history decodes")
        record.state = "Failed"
        try rejects("unverified assigned take rejected") { _ = try request.expectedDigest(in: [record]) }

        var reordered = project
        reordered.scenes.swapAt(0,1)
        try rejects("reordered shot during extraction rejected") { try request.attach(capture, to: &reordered, directory: temp) }
        var edited = project
        edited.scenes[1].setManualReference("")
        try rejects("edited target during extraction rejected") { try request.attach(capture, to: &edited, directory: temp) }
        var changedTargetTake = project
        changedTargetTake.scenes[1].video = clip.path
        try rejects("changed target take during extraction rejected") {
            try request.attach(capture, to: &changedTargetTake, directory: temp)
        }
        var changedSourceTake = project
        changedSourceTake.scenes[0].video = alternate.path
        try rejects("changed source take during extraction rejected") {
            try request.attach(capture, to: &changedSourceTake, directory: temp)
        }
        var duplicateID = project
        duplicateID.scenes[1].id = duplicateID.scenes[0].id
        try rejects("duplicate source and target identity rejected") {
            _ = try ContinuityRequest(project: duplicateID, targetIndex: 1)
        }
        try request.attach(capture, to: &project, directory: temp)
        guard let link = project.scenes[1].continuityReference,
              let fingerprint = LocalReview.fingerprint(project.scenes[1], project) else {
            throw ContinuityFailure("Missing reference or fingerprint")
        }
        let firstPath = project.scenes[1].image
        let stored = try Data(contentsOf: URL(fileURLWithPath: firstPath))
        let preserved = try Data(contentsOf: manual)
        try require(stored == capture.png && preserved == capture.png &&
                    project.scenes[0].video == clip.path && project.scenes[1].video == alternate.path &&
                    FileDigest.sha256(clip.path) == digest && FileDigest.sha256(path) == originalDigest,
                    "new PNG attached without modifying original media or target take")
        try require(oldFingerprint != nil && fingerprint != oldFingerprint, "continuity changes draft fingerprint")
        let key = LocalReview.key(project.scenes[1])
        let refresh = try ContinuityRequest(project: project, targetIndex: 1)
        try refresh.attach(second, to: &project, directory: temp)
        try require(project.scenes[1].image != firstPath && FileManager.default.fileExists(atPath: firstPath) &&
                    LocalReview.key(project.scenes[1]) == key &&
                    LocalReview.fingerprint(project.scenes[1], project) == fingerprint,
                    "repeat attachment preserves old PNG and matching draft identity")
        let roundTrip = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
        try require(roundTrip.scenes[1].continuityReference == link, "reference provenance survives save/reopen")
        var stale = roundTrip
        stale.scenes[0].video = alternate.path
        try require(LocalReview.fingerprint(stale.scenes[1], stale) == nil, "replaced source take invalidates reference")
        stale = roundTrip
        stale.scenes.swapAt(0,1)
        try require(LocalReview.fingerprint(stale.scenes[0], stale) == nil, "reordered source invalidates reference")

        // Exercise the same pure guard used by nextDraft, without starting the renderer.
        let snapshot = roundTrip.scenes[1]
        try require(LocalReview.continuitySnapshotMatches(snapshot, live: roundTrip), "unchanged live handoff permits pending draft")
        try require(!LocalReview.continuitySnapshotMatches(snapshot, live: stale), "live reorder rejects pending snapshot")
        var changedLive = roundTrip
        changedLive.scenes[0].video = alternate.path
        try require(!LocalReview.continuitySnapshotMatches(snapshot, live: changedLive), "live source selection rejects pending snapshot")
        changedLive = roundTrip
        changedLive.scenes[1].setManualReference(manual.path)
        try require(!LocalReview.continuitySnapshotMatches(snapshot, live: changedLive), "live reference replacement rejects pending snapshot")
        try require(!LocalReview.continuitySnapshotMatches(target, live: roundTrip), "new live continuity rejects unlinked pending snapshot")
        try require(LocalReview.continuitySnapshotMatches(target, live: legacy), "unlinked pending snapshot preserves legacy behavior")

        let studio = Studio(directory: temp.appendingPathComponent("Studio"))
        studio.p = project
        studio.index = 1
        var take = GenerationRecord(id: UUID(), projectID: project.id, sceneID: target.id,
            projectName: project.name, originalNumber: 2, operation: "Motion draft", started: Date())
        take.state = "Finished"
        take.outputPath = clip.path
        take.digest = digest
        studio.assign(take)
        try require(studio.p.scenes[1].video == alternate.path, "old mismatched take cannot replace selected footage")
        take.continuitySignature = link.signature
        studio.assign(take)
        try require(studio.p.scenes[1].video == clip.path, "verified matching take selectable")

        // Change only our disposable test copy, never the checked-in source.
        try Data([1,2,3]).write(to: clip)
        try require(LocalReview.fingerprint(project.scenes[1], project) == nil, "changed source bytes rejected")
        try rejects("source changed after extraction rejected") {
            var copy = legacy
            try request.attach(capture, to: &copy, directory: temp)
        }
        try FileManager.default.removeItem(at: clip)
        try FileManager.default.copyItem(at: alternate, to: clip)
        let png = URL(fileURLWithPath: project.scenes[1].image)
        try Data([1,2,3]).write(to: png)
        try require(LocalReview.fingerprint(project.scenes[1], project) == nil, "altered reference PNG rejected")
        try FileManager.default.removeItem(at: png)
        try require(LocalReview.fingerprint(project.scenes[1], project) == nil, "missing reference PNG rejected")
        project.scenes[1].setManualReference(manual.path)
        try require(project.scenes[1].continuityReference == nil &&
                    LocalReview.fingerprint(project.scenes[1], project) == oldFingerprint,
                    "manual reference clears provenance and retains old fingerprint semantics")
        try require(FileDigest.sha256(path) == originalDigest, "checked-in sample remains unchanged")
        print("PASS · continuity regression suite; no rendering or publishing invoked")
    }
}
