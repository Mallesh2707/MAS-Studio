import AppKit
import CryptoKit
import Foundation
import SwiftUI

struct RenderSettings: Codable, Equatable {
    var model = "fast"
    var seed = 1024
    var frames = 49
    var width = 384
    var title: String { model == "fast" ? "FastWan 2.2" : "Wan 2.2" }
    var signature: String { "v1|\(model)|\(seed)|\(frames)|\(width)|" }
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
               output == nil ? "preflight" : "render","--model",model,"--root",engineRoot.path]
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
        guard !busy, item.projectID==p.id, item.sceneID==p.scenes[index].id,
              let path=item.outputPath, let digest=item.digest, FileDigest.sha256(path)==digest,
              LocalReview.movie(path) != nil else {message="Check the scene and saved movie before assigning it.";return}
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
