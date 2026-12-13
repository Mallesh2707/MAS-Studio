import AppKit
import CryptoKit
import Foundation

let engineRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/MagicAstra", isDirectory: true)

enum LocalReview {
    static func file(_ path: String, types: Set<String>) -> URL? {
        guard path.hasPrefix("/"), !path.hasPrefix("//"), !path.contains("\u{0}") else { return nil }
        let url = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        guard types.contains(url.pathExtension.lowercased()),
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .volumeIsLocalKey, .isReadableKey, .fileSizeKey]),
              info.isRegularFile == true, info.volumeIsLocal == true, info.isReadable == true,
              (info.fileSize ?? 0) > 0 else { return nil }
        return url
    }

    // Probe the local ISO media file only on an explicit user action.
    static func movie(_ path: String) -> URL? {
        guard let url = file(path, types: ["mp4", "m4v", "mov"]) else { return nil }
        let task = Process(), output = Pipe()
        task.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffprobe")
        task.arguments = ["-v", "error", "-protocol_whitelist", "file", "-f", "mov",
                          "-select_streams", "V:0", "-show_entries", "stream=width,height",
                          "-of", "csv=p=0", url.path]
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0,
              let pair = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              pair.split(separator: ",").compactMap({ Int($0) }).filter({ $0 > 0 }).count == 2
        else { return nil }
        return url
    }

    static func key(_ shot: Shot) -> String {
        if let reference = shot.continuityReference { return "continuity-" + reference.sourceSceneID.uuidString.lowercased() }
        let stem = URL(fileURLWithPath: shot.image).deletingPathExtension().lastPathComponent
        let safe = stem.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        return safe.isEmpty ? "scene" : String(safe.prefix(64))
    }

    // The batch holds a project snapshot. Before skipping or starting each
    // pending draft, also verify that the live shot has not changed its handoff.
    // The existing fingerprint subsequently checks the actual source/PNG bytes.
    static func continuitySnapshotMatches(_ shot: Shot, live: Project) -> Bool {
        guard let current = live.scenes.first(where: { $0.id == shot.id }),
              current.continuityReference == shot.continuityReference else { return false }
        guard let link = shot.continuityReference else { return true }
        return current.image == shot.image && link.isAdjacent(to: current, in: live)
    }

    static func fingerprint(_ shot: Shot, _ owner: Project) -> String? {
        guard !shot.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {return nil}
        var hash = SHA256()
        if !shot.image.isEmpty {
            guard let url=file(shot.image,types:["png","jpg","jpeg","webp","heic","tiff","bmp"]),
                  let data=try? Data(contentsOf:url, options:.mappedIfSafe) else {return nil}
            hash.update(data: data)
        }
        if let reference = shot.continuityReference {
            guard reference.isCurrent(for: shot, in: owner) else { return nil }
            hash.update(data: Data(reference.signature.utf8))
        }
        let spec=owner.motion ?? RenderSettings()
        hash.update(data: Data(spec.signature.utf8))
        hash.update(data: Data(owner.generationPrompt(shot).utf8))
        return Data(hash.finalize()).base64EncodedString()
    }
}

extension Studio {
    func openMovie(_ path: String) {
        guard let movie = LocalReview.movie(path) else {
            message = "Select a readable local MP4, MOV or M4V with a video track."
            return
        }
        if !NSWorkspace.shared.open(movie) { message = "macOS could not open this movie." }
    }

    func startPendingDrafts() {
        guard !busy, batch == nil else { return }
        let candidates = p.scenes.filter { $0.video.isEmpty }
        guard !candidates.isEmpty else { message = "Every scene has footage assigned."; return }
        batch = (p, candidates)
        nextDraft()
    }

    func nextDraft() {
        guard let (owner, candidates) = batch else { return }
        var pending = candidates
        guard p.id == owner.id else {
            batch = nil
            message = "Project changed. Draft sequence stopped."
            return
        }
        while !pending.isEmpty {
            let shot = pending.removeFirst()
            guard LocalReview.continuitySnapshotMatches(shot, live: p) else {
                batch = nil
                message = "Scene order or continuity reference changed. Restart the draft sequence."
                return
            }
            let key = LocalReview.key(shot)
            guard let fingerprint = LocalReview.fingerprint(shot, owner) else {
                batch = nil
                message = "Stopped at " + key + ". Check the reference image and motion prompt."
                return
            }
            let exists = history.contains { record in
                guard record.operation == "Motion draft", record.state == "Finished",
                      record.projectID == owner.id || (record.savedProject != nil && record.savedProject == projectURL),
                      record.sceneID == shot.id, record.shotKey == key, record.draftFingerprint == fingerprint,
                      let file = record.outputPath else { return false }
                return record.digest != nil && record.digest == FileDigest.sha256(file) && LocalReview.movie(file) != nil
            }
            if exists { continue }
            batch = (owner, pending)
            generate(shot, draft: true, project: owner)
            return
        }
        batch = nil
        message = "No pending motion drafts. Review the local clips in Generation."
    }
}
