import SwiftUI
import Combine
import AppKit
import UniformTypeIdentifiers

struct MotionDesk: View {
    @ObservedObject var studio:Studio
    private var selected:Shot {studio.p.scenes[studio.index]}
    private var take:GenerationRecord? {
        let takes=studio.history.filter { $0.state=="Finished" && $0.projectID==studio.p.id && $0.sceneID==selected.id && $0.outputPath != nil }
        return takes.first(where:studio.takeMatchesContinuity) ?? takes.first
    }
    private var sceneColumn:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("Scenes").font(.headline)
                Spacer()
                Button {studio.p.scenes.append(Shot());studio.index=studio.p.scenes.count-1} label:{Image(systemName:"plus")}.help("New scene")
            }
            ScrollView {
                LazyVStack(alignment:.leading,spacing:5) {
                    ForEach(studio.p.scenes.indices,id:\.self) { i in
                        let scene=studio.p.scenes[i]
                        Button {studio.index=i} label:{
                            HStack(alignment:.top,spacing:9){
                                Text(String(format:"%02d",i+1)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                VStack(alignment:.leading,spacing:4) {
                                    Text(scene.title ?? "Untitled").fontWeight(.medium).lineLimit(1)
                                    Text(scene.prompt.isEmpty ? "Write a prompt" : scene.prompt).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                                Spacer()
                                if !scene.video.isEmpty {Image(systemName:"checkmark.circle.fill").foregroundStyle(.green)}
                            }.padding(10).frame(maxWidth:.infinity, alignment:.leading).background(studio.index==i ? Color.accentColor.opacity(0.16) : Color.clear,in:RoundedRectangle(cornerRadius:9)).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
            Divider()
            Button("Import prompts…") { if let f=studio.choose([.json]) {studio.ingest(f)} }
            Button("Export Wan2GP settings…") {studio.exportSettings()}.disabled(selected.prompt.isEmpty)
            Button("Try sample project") {
                studio.ingest(resources.appendingPathComponent("Integration/examples/video_history.json"))
            }
            Text("Open-Generative-AI video history or Wan2GP settings · JSON").font(.caption).foregroundStyle(.secondary)
        }.frame(width:189)
    }
    private var composer:some View {
        VStack(alignment:.leading,spacing:15) {
            HStack {
                Label("Motion studio", systemImage:"film.stack").font(.title2.bold())
                Spacer()
                Label("Local",systemImage:"lock.fill").font(.caption.weight(.semibold)).foregroundStyle(.green)
            }
            TextField("Scene title",text:Binding(get:{selected.title ?? ""},set:{studio.p.scenes[studio.index].title=$0})).textFieldStyle(.roundedBorder)
            Text("Describe one continuous shot").font(.headline)
            TextEditor(text:$studio.p.scenes[studio.index].prompt)
                .font(.body).scrollContentBackground(.hidden).padding(9).frame(minHeight:84,idealHeight:118,maxHeight:150)
                .background(.background,in:RoundedRectangle(cornerRadius:10)).overlay(RoundedRectangle(cornerRadius:10).stroke(.quaternary))
            HStack {
                Button("Reference image…"){ if let src=studio.choose([.image]) {studio.p.scenes[studio.index].setManualReference(src.path)} }
                if selected.image.isEmpty {Text("Text to video").foregroundStyle(.secondary)}
                else {
                    Text(URL(fileURLWithPath:selected.image).lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Button("Clear"){studio.p.scenes[studio.index].setManualReference("")}
                }
            }
            ContinuityPanel(studio:studio)
            HStack {
                Button("Generate take"){studio.generate(selected,draft:true)}.buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(selected.prompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                Button("Draft all pending"){studio.startPendingDrafts()}
                Spacer()
                Button("Edit scene"){studio.tab="Scenes"}
            }
            if studio.busy {ProgressView().progressViewStyle(.linear)}
            Divider()
            if let t=take, let file=t.outputPath {
                Button {studio.openMovie(file)} label:{
                    Filmstrip(file:URL(fileURLWithPath:file),strip:true).frame(height:112)
                }.buttonStyle(.plain).accessibilityLabel("Preview take")
                HStack {
                    Image(systemName:"play.rectangle.fill").font(.largeTitle).foregroundStyle(Color.accentColor)
                    VStack(alignment:.leading){
                        Text(selected.continuityReference == nil ? "Latest take" : (studio.takeMatchesContinuity(t) ? "Latest matching take" : "Earlier take · different reference")).font(.headline)
                        Text((t.recipe?.title ?? t.operation) + " · " + t.started.formatted()).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    SourceDetailButton(file:URL(fileURLWithPath:file),landscape:studio.p.landscape)
                    Button("Play"){studio.openMovie(file)}
                    Button(selected.video==file ? "Selected" : "Use take"){studio.assign(t)}.disabled(selected.video==file || !studio.takeMatchesContinuity(t))
                }
                if t.operation != "Restore detail" {
                    Button("Restore detail") { studio.restoreDetail(file,expectedDigest:t.digest) }
                        .help("Create a new local take. Inspect estimated detail before using it.")
                }
            } else {
                Label("Review each take before adding it to the cut.",systemImage:"play.rectangle").foregroundStyle(.secondary)
            }
            if !selected.video.isEmpty {
                HStack {
                    Button("Play assigned footage"){studio.openMovie(selected.video)}
                    if selected.video != take?.outputPath {
                        SourceDetailButton(file:URL(fileURLWithPath:selected.video),landscape:studio.p.landscape)
                        Button("Restore detail") { studio.restoreDetail(selected.video) }
                            .help("Restore the assigned clip into a separate take.")
                    }
                }
            }
        }
    }
    private var modelColumn:some View {
        VStack(alignment:.leading,spacing:15) {
            Text("Render settings").font(.headline)
            Picker("Model",selection:$studio.settings.model) {
                Text("FastWan 2.2 · 5B").tag("fast")
                Text("Wan 2.2 · 5B").tag("standard")
            }.labelsHidden().frame(maxWidth:.infinity)
            Text(studio.settings.model=="fast" ? "3 steps · Q6_K · Apple Metal" : "10 steps · Q4_K_S · Apple Metal").font(.caption).foregroundStyle(.secondary)
            if studio.settings.model=="fast" {
                Button("Choose FastWan weights…") {
                    if let f=studio.choose([UTType(filenameExtension:"gguf") ?? .data]) {
                        UserDefaults.standard.set(f.path,forKey:"fastModel")
                        studio.verifiedSettings=nil
                        studio.message="Weights selected. Check the engine before rendering."
                    }
                }
            }
            Divider()
            Picker("Decoder",selection:$studio.settings.decoderChoice) {
                Text("Preview").tag("preview")
                Text("Full VAE").tag("full")
            }.help("Full VAE uses the original decoder for finer details and takes more time.")
            Picker("Size",selection:$studio.settings.width){
                ForEach([384,416,448,512],id:\.self){ n in Text(RenderSettings(width:n).dimensions).tag(n) }
            }
            Text("Take size before export. Enlarging to \(studio.p.landscape ? "1920 × 1080" : "1080 × 1920") can soften fine details.").font(.caption).foregroundStyle(.secondary)
            Stepper("Frames   \(studio.settings.frames)",value:$studio.settings.frames,in:17...97,step:4)
            Text(String(format:"%.2f seconds at 16 fps",Double(studio.settings.frames)/16)).font(.caption).foregroundStyle(.secondary)
            HStack {
                Text("Seed")
                TextField("Seed",value:$studio.settings.seed,format:.number.grouping(.never)).textFieldStyle(.roundedBorder)
                Button {studio.settings.seed=Int.random(in:1...2147483646)} label:{Image(systemName:"dice")}.help("New seed")
            }
            Divider()
            if studio.verifiedSettings==studio.settings {Label("Engine verified",systemImage:"checkmark.seal.fill").foregroundStyle(.green)}
            Button("Check local engine"){studio.fire(studio.settings)}
            Text("Checks power, installed weights and the render queue. Jobs run one at a time.").font(.caption).foregroundStyle(.secondary)
            Button("Show exports") { NSWorkspace.shared.open(root.appendingPathComponent("Exports")) }
        }.padding(16).background(.regularMaterial,in:RoundedRectangle(cornerRadius:14)).frame(width:234)
    }
    var body:some View {
        HStack(alignment:.top,spacing:18) {
            sceneColumn
            Divider()
            ScrollView {composer.padding(2)}
            ScrollView {modelColumn}.frame(width:238)
        }.padding(16).disabled(studio.busy)
    }
}

private struct Cut: Identifiable,Sendable {
    let url:URL
    let expected:String?
    let info:String
    var id:URL {url}
    static func list(_ dir:URL) -> [Self] {
        let files=(try? FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:[.isRegularFileKey],options:[.skipsHiddenFiles])) ?? []
        return files.filter { $0.pathExtension=="mp4" && !$0.lastPathComponent.hasSuffix(".tmp.mp4") }.compactMap { file in
            let base=file.deletingPathExtension()
            var expected:String?
            var info="Local export"
            if let data=try? Data(contentsOf:base.appendingPathExtension("edl.json")), let item=try? JSONSerialization.jsonObject(with:data) as? [String:Any] {
                guard item["complete_length"] as? Bool==true else {return nil}
                expected=item["sha256"] as? String
                if let span=item["timeline"] as? [Int],span.count==2,let fps=item["fps"] as? Int,fps>0 {
                    info="\(span[1]-span[0]) frames  ·  \(fps) fps  ·  \((span[1]-span[0])/fps) s"
                }
            } else if let data=try? Data(contentsOf:base.appendingPathExtension("review.json")), let item=try? JSONSerialization.jsonObject(with:data) as? [String:Any] {
                expected=item["sha256"] as? String
            }
            return Cut(url:file,expected:expected,info:info)
        }.sorted {$0.url.lastPathComponent<$1.url.lastPathComponent}
    }
}
private final class CutStore: ObservableObject {
    @Published var files:[Cut]=[]
    @Published var checks:[URL:String]=[:]
    @Published var documents:[URL]=[]
}
struct Deliveries: View {
    @ObservedObject var studio:Studio
    @StateObject private var data=CutStore()
    private var folder:URL { studio.reviewDirectory.isEmpty ? root.appendingPathComponent("Exports") : URL(fileURLWithPath:studio.reviewDirectory) }
    private func reload() {
        data.files=Cut.list(folder)
        data.checks.removeAll()
        data.documents=((try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)) ?? []).filter{$0.lastPathComponent.hasSuffix("Audit.md")}
    }
    private func inspect(_ cut:Cut) {
        data.checks[cut.url]="Verifying…"
        Task {
            let actual=await Task.detached(priority:.utility){ FileDigest.sha256(cut.url.path) }.value
            data.checks[cut.url] = actual != nil && actual == cut.expected ? "SHA-256 matches" : "File changed or unreadable"
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                HStack {
                    Label("Review cuts",systemImage:"rectangle.stack").font(.title.bold())
                    Spacer()
                    Button("Exports"){studio.reviewDirectory="";UserDefaults.standard.removeObject(forKey:"reviewDirectory");reload()}
                    Button("Choose folder…"){
                        let panel=NSOpenPanel()
                        panel.canChooseDirectories=true;panel.canChooseFiles=false
                        if panel.runModal() == .OK, let dir=panel.url {
                            studio.reviewDirectory=dir.path
                            UserDefaults.standard.set(dir.path,forKey:"reviewDirectory")
                            reload()
                        }
                    }
                    Button {reload()} label:{Image(systemName:"arrow.clockwise")}.help("Refresh cuts")
                }
                Text(folder.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).textSelection(.enabled)
                ForEach(data.files) { cut in
                    HStack(spacing:18) {
                        Button {studio.openMovie(cut.url.path)} label:{
                            Filmstrip(file:cut.url,strip:false).frame(width:66,height:116)
                        }.buttonStyle(.plain).accessibilityLabel("Play "+cut.url.lastPathComponent)
                        VStack(alignment:.leading,spacing:9){
                            Text(cut.url.deletingPathExtension().lastPathComponent).font(.title3.weight(.semibold)).lineLimit(1)
                            HStack {
                                Text(cut.info).foregroundStyle(.secondary)
                                SourceDetailButton(file:cut.url)
                            }
                            HStack{
                                Button("Play movie"){studio.openMovie(cut.url.path)}.buttonStyle(.borderedProminent)
                                Button("Show in Finder"){NSWorkspace.shared.activateFileViewerSelecting([cut.url])}
                                if cut.expected != nil { Button("Verify file"){inspect(cut)} }
                                let srt=cut.url.deletingPathExtension().appendingPathExtension("srt")
                                if FileManager.default.fileExists(atPath:srt.path) {Button("Subtitles"){NSWorkspace.shared.activateFileViewerSelecting([srt])}}
                            }
                        }
                        Spacer()
                        Text(data.checks[cut.url] ?? "Review required").font(.callout)
                    }.padding(15).background(.regularMaterial,in:RoundedRectangle(cornerRadius:14))
                }
                if data.files.isEmpty {Text("Choose a folder containing finished MP4s or export a reel from Scenes.")}
                ForEach(data.documents,id:\.self) { url in
                    Button("Show " + url.lastPathComponent) {NSWorkspace.shared.activateFileViewerSelecting([url])}
                }
                Text("A matching checksum confirms file identity. Verify creative quality, rights, playback and platform settings separately.").font(.callout).foregroundStyle(.secondary)
            }.padding(22)
        }.onAppear{reload()}.onChange(of:studio.reviewDirectory){reload()}
    }
}
