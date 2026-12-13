import AppKit
import CryptoKit
import Foundation
import SwiftUI

struct RenderSettings: Codable, Equatable {
    var model = "fast"
    var seed = 1024
    var frames = 49
    var width = 384
    var decoder: String?
    var decoderChoice: String {
        get { decoder ?? "preview" }
        set { decoder = newValue == "full" ? "full" : nil }
    }
    var title: String { model == "fast" ? "FastWan 2.2" : "Wan 2.2" }
    var signature: String { (decoderChoice == "full" ? "v2-full|" : "v1|") + "\(model)|\(seed)|\(frames)|\(width)|" }
    var dimensions: String {
        let h=[384:672,416:736,448:800,512:896][width] ?? 0
        return "\(width) × \(h)"
    }
    static var weights: String {
        let fallback=engineRoot.appendingPathComponent("Models/Wan-5B/FastWan2.2-TI2V-5B-Q6_K.gguf").path
        return UserDefaults.standard.string(forKey:"fastModel") ?? fallback
    }
    func args(output: URL?, prompt:String, image:String, length:Int) -> [String] {
        var a=["-I","-B","-u", resources.appendingPathComponent("Engine/render.py").path,
               output == nil ? "preflight" : "render","--model",model,"--decoder",decoderChoice,"--root",engineRoot.path]
        if model == "fast" { a += ["--fast-model",Self.weights] }
        if let file=output {
            a += ["--output",file.path,"--prompt="+prompt,"--width",String(width),
                  "--seed",String(seed),"--frames",String(length)]
            if !image.isEmpty {a += ["--image",image]}
        }
        return a
    }
}

enum FileDigest {
    static func sha256(_ path:String) -> String? {
        guard let file=try? FileHandle(forReadingFrom:URL(fileURLWithPath:path)) else{return nil}
        defer {try? file.close()}
        var hash=SHA256()
        do {
            while let block=try file.read(upToCount:1048576), !block.isEmpty { hash.update(data:block) }
        } catch {return nil}
        return hash.finalize().map {String(format:"%02x",$0)}.joined()
    }
}

private struct DetailReceipt: Decodable, Sendable {
    let output, sha256, source_sha256: String
    let frames, width, height: Int

    func verify(input: URL, expected: SourceDetail, destination: URL) throws {
        guard output == destination.path, source_sha256 == expected.sha256,
              frames == expected.frames, FileDigest.sha256(input.path) == expected.sha256,
              LocalReview.movie(destination.path)?.path == destination.path else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let result = try SourceDetail.inspect(destination).0
        guard result.sha256 == sha256, result.frames == frames,
              result.width == width, result.height == height,
              width > expected.width, height > expected.height,
              result.restored, result.source_sha256 == source_sha256,
              result.shots.first?.width == expected.width,
              result.shots.first?.height == expected.height else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }
}

extension Studio {
    func restoreDetail(_ path: String, expectedDigest: String? = nil) {
        guard !busy, batch == nil, historyOK else {
            message = "Finish the current job and check generation history first."
            return
        }
        let python = engineRoot.appendingPathComponent("Engine/.venv/bin/python")
        let script = resources.appendingPathComponent("Engine/detail.py")
        guard FileManager.default.isExecutableFile(atPath: python.path),
              FileManager.default.isReadableFile(atPath: script.path) else {
            message = "Check the local detail engine and Python environment."
            return
        }
        let shot = p.scenes[index], id = UUID()
        let origin = history.first { $0.projectID == p.id && $0.sceneID == shot.id &&
            $0.state == "Finished" && $0.outputPath == path }
        let destination = queue.deletingLastPathComponent().appendingPathComponent("Exports")
            .resolvingSymlinksInPath().appendingPathComponent("Detail-\(id.uuidString).mp4")
        var item = GenerationRecord(id: id, projectID: p.id, sceneID: shot.id, projectName: p.name,
            originalNumber: index+1, operation: "Restore detail", started: Date(), savedProject: projectURL)
        item.outputPath = destination.path
        item.shotKey = LocalReview.key(shot)
        addRecord(item)
        guard historyOK else { return }
        busy = true
        stopped = false
        progress = 0
        message = "Checking motion take…"
        Task {
            var ok = false
            defer {
                busy = false
                process = nil
                if stopped { message = "Restoration cancelled." }
                finishRecord(id, ok && !stopped)
            }
            do {
                let (input, source) = try await Task.detached(priority: .utility) {
                    guard let clip = LocalReview.file(path, types: ["mp4"]) else {
                        throw CocoaError(.fileReadUnsupportedScheme)
                    }
                    return (clip, try SourceDetail.inspect(clip).0)
                }.value
                guard !stopped else { return }
                guard source.can_restore == true else {
                    message = "Use a silent, single-track portrait MP4, 64–512 px wide, 96–896 px tall, 2–241 frames, square pixels and constant 1–60 fps."
                    return
                }
                guard expectedDigest == nil || expectedDigest == source.sha256 else {
                    message = "This take changed since generation. Check the original file."
                    return
                }
                guard !FileManager.default.fileExists(atPath: destination.path) else {
                    message = "The new output path is already in use."
                    return
                }
                let task = Process(), pipe = Pipe()
                task.executableURL = python
                task.arguments = ["-I", "-B", script.path, "--input", input.path, "--output", destination.path]
                task.standardOutput = pipe
                task.standardError = pipe
                process = task
                message = "Restoring a new take locally. Your scene stays unchanged."
                try task.run()
                var receipt: DetailReceipt?
                var tail = ""
                for try await line in pipe.fileHandleForReading.bytes.lines {
                    if let value = try? JSONDecoder().decode(DetailReceipt.self, from: Data(line.utf8)) {
                        receipt = value
                    } else if !line.isEmpty {
                        tail = String(line.prefix(240))
                    }
                }
                task.waitUntilExit()
                guard !stopped else { return }
                guard task.terminationStatus == 0, let receipt else {
                    message = tail.isEmpty ? "The detail engine returned no verified result." : tail
                    return
                }
                message = "Verifying the restored take and its source…"
                try await Task.detached(priority: .utility) {
                    try receipt.verify(input: input, expected: source, destination: destination)
                }.value
                guard !stopped, let i = history.firstIndex(where: { $0.id == id }) else { return }
                history[i].digest = receipt.sha256
                if origin?.digest == source.sha256 { history[i].continuitySignature = origin?.continuitySignature }
                lastMovie = destination.path
                progress = 1
                message = "Saved \(receipt.width) × \(receipt.height). Compare faces and motion before using this take."
                ok = true
            } catch { message = error.localizedDescription }
        }
    }
}

struct Imported: Decodable {
    struct Scene: Decodable {let title:String, prompt:String}
    let shots:[Scene], warnings:[String]
    static func read(_ file:URL) throws -> Self {
        let task=Process(), pipe=Pipe()
        task.executableURL=URL(fileURLWithPath:pythonPath)
        task.arguments=["-I","-B",resources.appendingPathComponent("Integration/import_oga.py").path,file.path]
        task.standardOutput=pipe
        task.standardError=pipe
        try task.run()
        let bytes=pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus==0 else {
            throw NSError(domain:"MAS",code:2,userInfo:[NSLocalizedDescriptionKey:String(decoding:bytes.prefix(320),as:UTF8.self)])
        }
        return try JSONDecoder().decode(Imported.self,from:bytes)
    }
}
private struct RenderEvent: Decodable {
    let event:String
    var message:String?, progress:Double?, sha256:String?
}
extension Studio {
    func ingest(_ file:URL) {
        guard !busy else {return}
        do {
            let imported=try Imported.read(file)
            guard !imported.shots.isEmpty else { message="No prompts in this file.";return }
            var project=Project()
            project.name=file.deletingPathExtension().lastPathComponent
            project.motion=settings
            project.scenes=imported.shots.map { row in
                var shot=Shot()
                shot.title=row.title
                shot.prompt=row.prompt
                return shot
            }
            let previous=(p.id,p.scenes[index].id)
            parked[p.id]=(p,projectURL)
            p=project
            projectURL=nil
            index=0
            lastMovie=nil
            returnScene=previous
            message="Imported \(p.scenes.count) prompts. " + imported.warnings.joined(separator:" ")
            tab="Motion"
        } catch {message=error.localizedDescription}
    }
    func assign(_ item:GenerationRecord) {
        guard !busy, item.state == "Finished", item.projectID==p.id, item.sceneID==p.scenes[index].id,
              let path=item.outputPath, let digest=item.digest,
              let local=LocalReview.movie(path), FileDigest.sha256(local.path)==digest
        else {message="Check the scene and saved movie before assigning it.";return}
        if let reference=p.scenes[index].continuityReference {
            guard reference.isCurrent(for:p.scenes[index],in:p), takeMatchesContinuity(item) else {
                message="This take does not match a valid continuity reference. Refresh or clear the reference, or choose a matching take."
                return
            }
        }
        p.scenes[index].video=path
        message="Selected this take for scene \(index+1). Save your project to keep the change."
    }
    func fire(_ config:RenderSettings,output:URL?=nil,prompt:String="",image:String="",frames:Int=49,completion:@escaping(Bool)->Void={_ in}) {
        guard !busy else {return}
        let task=Process(), pipe=Pipe()
        task.executableURL=URL(fileURLWithPath:pythonPath)
        task.arguments=config.args(output:output,prompt:prompt,image:image,length:frames)
        task.standardOutput=pipe
        task.standardError=pipe
        busy=true
        progress=0
        stopped=false
        process=task
        verifiedSettings=nil
        message="Checking model files and AC power…"
        Task {
            var ok=false, ready=false
            var digest:String?
            defer {
                self.busy=false
                self.process=nil
                if stopped {message="Operation cancelled."}
                completion(ok && !stopped)
            }
            do {
                guard !stopped else {return}
                try task.run()
                for try await line in pipe.fileHandleForReading.bytes.lines {
                    guard let event=try? JSONDecoder().decode(RenderEvent.self,from:Data(line.utf8)) else {
                        if !line.isEmpty {message=String(line.prefix(240))}
                        continue
                    }
                    if let value=event.progress { progress=min(1,max(0,value)) }
                    if let info=event.message { message=info }
                    if event.event=="ready" {ready=true}
                    if event.event=="complete" {digest=event.sha256}
                }
                task.waitUntilExit()
                guard !stopped, task.terminationStatus==0 else {return}
                if let out=output {
                    guard let h=digest, h==FileDigest.sha256(out.path), LocalReview.movie(out.path) != nil
                    else {message="Could not verify the completed MP4.";return}
                    if let i=history.firstIndex(where:{$0.outputPath==out.path}) {history[i].digest=h}
                    lastMovie=out.path
                    message="Saved and verified " + out.lastPathComponent
                } else {
                    guard ready else {message="The renderer returned no readiness result.";return}
                    message=config.title+" is ready for local generation."
                }
                verifiedSettings=config
                progress=1
                ok=true
            } catch {message=error.localizedDescription}
        }
    }
}
enum StudioTest {
    @MainActor static func check(_ json:String) throws {
        let temp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:temp)}
        let s=Studio(directory:temp)
        let url=URL(fileURLWithPath:json)
        let data=try Imported.read(url)
        let old=s.p.id
        s.ingest(url)
        guard !data.shots.isEmpty, s.p.scenes.count==data.shots.count,
              s.p.id != old, s.parked[old] != nil, s.p.scenes.allSatisfy({$0.video.isEmpty && $0.image.isEmpty}),
              let a=LocalReview.fingerprint(s.p.scenes[0],s.p) else {throw CocoaError(.fileReadCorruptFile)}
        s.settings.seed+=1
        let b=LocalReview.fingerprint(s.p.scenes[0],s.p)
        let encoded=try JSONEncoder().encode(s.p)
        let copy=try JSONDecoder().decode(Project.self,from:encoded)
        guard let b, a != b, copy.motion==s.settings, s.history.isEmpty, s.jobs.isEmpty else {throw CocoaError(.fileReadCorruptFile)}
        let test="A rain drop · वर्षा\n'quoted' + (1+1)"
        let file=temp.appendingPathComponent("settings.json")
        try Upstream.settings(prompt:test,seed:37,frames:49).write(to:file)
        let back=try Imported.read(file)
        guard back.shots.first?.prompt==test else {throw CocoaError(.fileReadCorruptFile)}
        print("PASS · upstream JS settings builder → Swift → JSON → Python → Swift")
        print("PASS · \(data.shots.count) prompts · independent scene IDs and settings · no automatic job")
    }
}
