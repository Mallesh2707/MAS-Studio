import SwiftUI
import Combine
import AppKit
import UniformTypeIdentifiers

let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MAS Studio", isDirectory: true)
let resources = Bundle.main.resourceURL ?? Bundle.main.bundleURL
let pythonPath = "/opt/homebrew/bin/python3.13"
struct Shot: Codable, Identifiable {
    var id = UUID()
    var title: String?
    var beatEnd: String?
    var shotRole: String?
    var captionPosition: String?
    var captionEmphasis: String?
    var styles: Set<SceneStyle>?
    var continuityReference: ContinuityReference?
    var image="", prompt="", video="", voice="", hindi="", caption=""
}
struct Project: Codable, Identifiable {
    var id = UUID()
    var name="Untitled Reel", music="", rights="", cover=""
    var voiceParagraph: String?
    var conceptBrief: String?
    var seriesID: UUID?
    var seriesName: String?
    var episodePrompt: String?
    var seriesVisualDirection: String?
    var seriesVoiceDirection: String?
    var seriesCaptionDirection: String?
    var seriesWordsDirection: String?
    var seriesCoverDirection: String?
    var narrationWAV: String?
    var cinematicMythology: Bool?
    var duckMusic: Bool? = false
    var motion: RenderSettings?
    var coverFrames: Int?
    var voiceStyle: String?
    var landscape=false, scenes=[Shot()]
}
enum Destination: String, CaseIterable, Codable {
    case instagram="Instagram Reels", youtube="YouTube Shorts", facebook="Facebook Reels"
}
protocol PublishingAdapter { var destination: Destination { get }; var connected: Bool { get } }
struct DisconnectedAdapter: PublishingAdapter {
    let destination: Destination
    let connected=false
}
struct Job: Codable, Identifiable {
    var id=UUID()
    var project: Project
    var shot: Shot
    var date: Date, zone: String, targets: [Destination]
    var status="Draft", result=""
}
@MainActor final class Studio: ObservableObject {
    @Published var date=Date().addingTimeInterval(3600)
    @Published var zone=TimeZone.current.identifier
    @Published var targets=Set<Destination>()
    @Published var p=Project()
    @Published var jobs=[Job]()
    @Published var index=0
    @Published var message="Ready"
    @Published var showCaptionGuide=false
    @Published var busy=false
    @Published var lastMovie: String?
    @Published var batch: (Project, [Shot])?
    var projectURL: URL?, process: Process?, stopped=false
    var continuityTask: Task<ContinuityCapture, Error>?
    @Published var tab = "Motion"
    @Published var progress = 0.0
    @Published var verifiedSettings: RenderSettings?
    @Published var reviewDirectory = UserDefaults.standard.string(forKey: "reviewDirectory") ?? ""
    var settings: RenderSettings {
        get { p.motion ?? RenderSettings() }
        set { p.motion = newValue }
    }
    @Published var history = [GenerationRecord]()
    var historyOK = true
    @Published var returnScene: (UUID, UUID)?
    var parked = [UUID:(Project, URL?)]()
    let queue: URL
    let historyFile: URL
    init(directory: URL = root){
        queue = directory.appendingPathComponent("Queue.json")
        historyFile = directory.appendingPathComponent("GenerationHistory.json")
        do {
            try FileManager.default.createDirectory(at: directory.appendingPathComponent("Exports"), withIntermediateDirectories: true)
        } catch { message = error.localizedDescription }
        if FileManager.default.fileExists(atPath: historyFile.path) {
            do {
                history = try JSONDecoder().decode([GenerationRecord].self, from: Data(contentsOf: historyFile))
                for i in history.indices where history[i].state == "Running" {
                    history[i].state = "Interrupted"
                    history[i].ended = history[i].started
                    history[i].note = "Completion time unknown after restart."
                }
                persistHistory()
            } catch { historyOK = false; message = "Cannot read generation history. Back it up and repair the JSON before generating." }
        }
        do {
            if FileManager.default.fileExists(atPath:queue.path){
                jobs=try JSONDecoder().decode([Job].self,from:Data(contentsOf:queue))
                for i in jobs.indices where jobs[i].status=="Running" { jobs[i].status="Failed"; jobs[i].result="Interrupted before completion." }
            }
        } catch { message=error.localizedDescription }
    }
    func persist(){ do { try JSONEncoder().encode(jobs).write(to:queue,options:.atomic) } catch {message=error.localizedDescription} }
    func choose(_ types:[UTType])->URL?{
        let panel=NSOpenPanel(); panel.allowedContentTypes=types
        return panel.runModal() == .OK ? panel.url : nil
    }
    func load(_ url:URL){ do {
        let proj=try JSONDecoder().decode(Project.self,from:Data(contentsOf:url))
        guard !proj.scenes.isEmpty else {message="Project needs a scene.";return}
        parked[p.id] = (p, projectURL); p=proj; projectURL=url; index=0; lastMovie=nil; message="Opened \(proj.name)"
    } catch {message=error.localizedDescription} }
    func save(){ do {
        if projectURL==nil { let panel=NSSavePanel(); let dir=root.appendingPathComponent("Projects"); try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);panel.directoryURL=dir;panel.allowedContentTypes=[.json];panel.nameFieldStringValue=p.name+".json"
            guard panel.runModal() == .OK else{return};projectURL=panel.url }
        if let url=projectURL {try JSONEncoder().encode(p).write(to:url,options:.atomic); message="Saved \(url.lastPathComponent)"}
    } catch {message=error.localizedDescription} }

    func enqueue(_ date:Date,_ zone:String,_ targets:[Destination]){
        guard TimeZone(identifier:zone) != nil, !p.name.isEmpty, !p.scenes[index].prompt.isEmpty else {message="Enter a project name, prompt and valid time zone.";return}
        guard !jobs.contains(where:{$0.project.id==p.id && $0.shot.id==p.scenes[index].id && abs($0.date.timeIntervalSince(date))<60 && $0.status != "Cancelled"}) else {message="This scene is already queued for that minute.";return}
        jobs.append(Job(project:p,shot:p.scenes[index],date:date,zone:zone,targets:targets));persist();message="Draft queued locally"
    }
    func run(_ args:[String],output:URL,complete:@escaping(Bool)->Void){
        guard !busy, historyOK else{message="The studio is busy or history is unavailable.";return}
        let operation = args.first == "voice" ? "Generate local Hindi WAV" : (args.first == "export" ? "Export Reel" : nil)
        let operationID = UUID()
        if let operation {
            addRecord(GenerationRecord(id: operationID, projectID: p.id, sceneID: nil, projectName: p.name,
                originalNumber: 0, operation: operation, started: Date()))
        }
        func finish(_ success: Bool) {
            if operation != nil { finishRecord(operationID, success) }
            complete(success)
        }
        let proc=Process(), pipe=Pipe()
        proc.executableURL=URL(fileURLWithPath:pythonPath)
        proc.arguments=["-I","-B","-u",resources.appendingPathComponent("Sources/worker.py").path]+args
        proc.standardOutput=pipe;proc.standardError=pipe
        stopped=false;busy=true;process=proc;message="Starting local worker…"
        Task {
            do {
                guard !stopped else { busy=false; process=nil; message="Cancelled"; finish(false); return }
                try proc.run()
                var tail=""
                for try await line in pipe.fileHandleForReading.bytes.lines {if !line.isEmpty {tail=line;message=line}}
                proc.waitUntilExit()
                let ok = !stopped && proc.terminationStatus==0 && FileManager.default.fileExists(atPath:output.path)
                busy=false;process=nil
                if ok { message="Saved \(output.lastPathComponent)";if output.pathExtension == "mp4" {lastMovie=output.path} }
                else { message=stopped ? "Cancelled" : (tail.isEmpty ? "Worker exited \(proc.terminationStatus)" : tail) }
                finish(ok)
            } catch {busy=false;process=nil;message=error.localizedDescription;finish(false)}
        }
    }
    func cancel(){ stopped=true; batch=nil; continuityTask?.cancel(); if let proc=process,proc.isRunning {proc.terminate()} }
    func generate(_ shot:Shot, jobID:UUID?=nil, quick:Bool=false, draft:Bool=false, project:Project?=nil){
        guard !busy, historyOK else { batch=nil; message="Check the current job and history."; return }
        let owner = project ?? p
        if let reference = shot.continuityReference, !reference.isCurrent(for: shot, in: owner) {
            batch = nil
            message = "Continuity reference is stale or missing. Reattach the previous final frame or clear the reference."
            if let id = jobID, let i = jobs.firstIndex(where: { $0.id == id }) {
                jobs[i].status = "Failed"; jobs[i].result = message; persist()
            }
            return
        }
        let reviewOnly = quick || draft
        let recordID = jobID ?? UUID()
        history.removeAll { $0.id == recordID }
        let key = LocalReview.key(shot)
        let output = queue.deletingLastPathComponent().appendingPathComponent("Exports/Shot-\(key)-\(recordID.uuidString).mp4")
        var record = GenerationRecord(id: recordID, projectID: owner.id, sceneID: shot.id,
            projectName: owner.name, originalNumber: (owner.scenes.firstIndex { $0.id == shot.id } ?? 0) + 1,
            operation: draft ? "Motion draft" : (quick ? "Motion diagnostic" : (jobID == nil ? "Full shot" : "Scheduled full shot")),
            started: Date(), savedProject: owner.id == p.id ? projectURL : nil)
        record.shotKey = key
        record.recipe = owner.motion ?? RenderSettings()
        record.continuitySignature = shot.continuityReference?.signature
        record.outputPath = output.path
        if draft { record.draftFingerprint = LocalReview.fingerprint(shot, owner) }
        addRecord(record)
        guard historyOK else { batch=nil; return }
        let recipe=owner.motion ?? RenderSettings()
        fire(recipe, output: output, prompt: owner.generationPrompt(shot), image: shot.image, frames: quick ? 17 : recipe.frames) { ok in
            if ok && draft { self.message = "Draft saved. Review the movement before assigning footage." }
            self.finishRecord(recordID, ok)
            if self.batch != nil {
                guard ok, !self.stopped, self.historyOK else { self.batch=nil; return }
                self.nextDraft()
                return
            }
            if let id=jobID,let i=self.jobs.firstIndex(where:{$0.id==id}) {
                self.jobs[i].status=ok ? "Ready" : (self.stopped ? "Cancelled" : "Failed")
                self.jobs[i].result=ok ? output.path : self.message; self.persist()
            }
            if ok && quick { self.message = "Diagnostic preview: inspect movement and lighting. Scene footage is unchanged. " + output.path }
            if ok && !reviewOnly, owner.id != self.p.id, var draft = self.parked[owner.id], let i = draft.0.scenes.firstIndex(where: { $0.id == shot.id }) { draft.0.scenes[i].video = output.path; self.parked[owner.id] = draft }
            if ok && !reviewOnly, owner.id == self.p.id,let i=self.p.scenes.firstIndex(where:{$0.id==shot.id}) { self.p.scenes[i].video=output.path }
        }
    }
    func tick(){guard !busy,let i=jobs.firstIndex(where:{$0.status=="Draft" && $0.date<=Date()}) else{return}
        jobs[i].status="Running";persist();generate(jobs[i].shot,jobID:jobs[i].id,project:jobs[i].project)
    }
    func export(){
        if p.cinematicMythology == true {
            let review = NSAlert()
            review.messageText = "Review the cinematic sequence before export"
            review.informativeText = "Play each shot. Confirm the action and reaction read on mute, faces and wardrobe match the keyframes, and the original Hindi narration flows across scenes. Check that each short English caption matches its spoken beat."
            review.addButton(withTitle: "Return to scenes")
            review.addButton(withTitle: "Reviewed · export")
            guard review.runModal() == .alertSecondButtonReturn else { return }
        }
        let out=root.appendingPathComponent("Exports/Reel-\(UUID()).mp4")
        let temp=FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json")
        do {try JSONEncoder().encode(p).write(to:temp); run(["export",temp.path,out.path] + (p.cinematicMythology == true ? ["--reviewed"] : []),output:out){_ in try? FileManager.default.removeItem(at:temp)}}
        catch {message=error.localizedDescription}
    }
}
enum WorkflowStage: String, CaseIterable {
    case scenes = "Scenes"
    case generation = "Generation"
    case audit = "Pre-publish audit"
    case schedule = "Schedule"
}

extension Studio {
    func openStage(_ stage: WorkflowStage) { tab = stage.rawValue }

    func stageDetail(_ stage: WorkflowStage) -> String {
        switch stage {
        case .scenes:
            let assigned = p.scenes.filter { !$0.video.isEmpty }.count
            let voice = p.cinematicMythology == true
                ? ((p.narrationWAV ?? "").isEmpty ? "Project WAV needed" : "Project WAV selected")
                : "Per-scene narration"
            return "\(assigned) of \(p.scenes.count) scenes have footage assigned · " + voice
        case .generation:
            guard let job = history.first(where: { $0.projectID == p.id }) else { return "No recent app jobs for this project." }
            return job.operation + " · " + job.state
        case .audit:
            return "Choose the exported MP4, run technical checks, then review the story, sound and rights."
        case .schedule:
            let count = jobs.filter { $0.project.id == p.id && $0.status == "Draft" }.count
            return "\(count) local draft jobs queued · Paused in preview."
        }
    }
}

struct WorkflowPanel: View {
    @ObservedObject var studio: Studio
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Concept brief").font(.headline)
                TextField("What should viewers see, hear and take away?", text: Binding(
                    get: { studio.p.conceptBrief ?? "" }, set: { studio.p.conceptBrief = $0 }
                ), axis: .vertical).lineLimit(2...5).textFieldStyle(.roundedBorder)
                ForEach(WorkflowStage.allCases, id: \.self) { stage in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(stage.rawValue).font(.headline)
                            Text(studio.stageDetail(stage)).font(.callout)
                        }
                        Spacer()
                        Button("Open " + stage.rawValue) { studio.openStage(stage) }
                    }
                }
                Divider()
                Text("Accounts and publishing").font(.headline)
                Text("No accounts connected. Publishing to explicitly connected, eligible accounts is planned.")
            }.padding().frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
struct Editor: View {
    @StateObject var s=Studio()
    func asset(_ label:String,_ path:Binding<String>,_ types:[UTType])->some View {
        HStack{Button(label){if let u=s.choose(types){path.wrappedValue=u.path}}
            Text(path.wrappedValue.isEmpty ? "None selected" : URL(fileURLWithPath:path.wrappedValue).lastPathComponent).lineLimit(1)
            if !path.wrappedValue.isEmpty{Button("Clear"){path.wrappedValue=""}}}
    }
    var body:some View {
        VStack(alignment:.leading){
            HStack{TextField("Project name",text:$s.p.name).font(.title2)
                Button("New"){s.parked[s.p.id] = (s.p,s.projectURL);s.p=Project();s.projectURL=nil;s.index=0;s.lastMovie=nil;s.tab="Motion"}
                Button("Open"){if let u=s.choose([.json]){s.load(u);s.tab="Scenes"}}
                Button("Save"){s.save()}
                Button("Export Reel"){s.export()}.buttonStyle(.borderedProminent)
            }.disabled(s.busy)
            if let target = s.returnScene, !s.busy {
                Button("Return to previous project") {
                    guard !s.busy else {return}
                    s.navigate(projectID: target.0, sceneID: target.1, saved: nil)
                    s.returnScene = nil
                }
            }
            Picker("Workspace",selection:$s.tab) {
                ForEach(["Motion","Cuts","Home","ConceptKit","Workflow","Scenes","Generation","Schedule","Pre-publish audit"],id:\.self){ tab in
                    Text(tab=="Pre-publish audit" ? "Audit" : tab).tag(tab)
                }
            }.labelsHidden().pickerStyle(.segmented).padding(.vertical,4)
            TabView(selection: $s.tab) {
                MotionDesk(studio: s).tabItem { Text("Motion") }.tag("Motion")
                Deliveries(studio: s).tabItem { Text("Cuts") }.tag("Cuts")
                HomePanel(studio: s).tabItem { Text("Home") }.tag("Home")
                SeriesPanel(studio: s).tabItem { Text("ConceptKit") }.tag("ConceptKit")
                WorkflowPanel(studio: s).tabItem { Text("Workflow") }.tag("Workflow")
                HStack(alignment:.top){
                    VStack{List(s.p.scenes.indices,id:\.self){i in Button(s.p.scenes[i].title ?? "Scene \(i+1)"){s.index=i}.foregroundStyle(i==s.index ? Color.accentColor : Color.primary)}
                        Button("Add scene"){s.p.scenes.append(Shot());s.index=s.p.scenes.count-1}.disabled(s.busy)
                        HStack{Button("↑"){s.p.scenes.swapAt(s.index,s.index-1);s.index-=1}.disabled(s.busy || s.index==0)
                            Button("↓"){s.p.scenes.swapAt(s.index,s.index+1);s.index+=1}.disabled(s.busy || s.index+1==s.p.scenes.count)}
                    }.frame(width:125)
                    ScrollView{VStack(alignment:.leading,spacing:10){
                        Text(s.p.scenes[s.index].title ?? "Scene \(s.index+1)").font(.headline)
                        if let seriesName=s.p.seriesName {
                            Text(seriesName + " · ConceptKit").font(.caption)
                            if let prompt = s.p.episodePrompt, !prompt.isEmpty {
                                Text(prompt).font(.callout).textSelection(.enabled)
                            }
                            DisclosureGroup("Episode directions") {
                                Text(s.p.seriesVoiceDirection ?? "").font(.caption).textSelection(.enabled)
                                Text(s.p.seriesCaptionDirection ?? "").font(.caption).textSelection(.enabled)
                                Text(s.p.seriesWordsDirection ?? "").font(.caption).textSelection(.enabled)
                                Text(s.p.seriesCoverDirection ?? "").font(.caption).textSelection(.enabled)
                            }
                        }
                        Toggle("Cinematic Mythology · project preset", isOn: Binding(get: { s.p.cinematicMythology == true }, set: { s.p.cinematicMythology = $0 }))
                        if s.p.cinematicMythology == true {
                            Picker("Shot role", selection: Binding(get: { s.p.scenes[s.index].shotRole ?? "Action" }, set: { s.p.scenes[s.index].shotRole = $0 })) {
                                ForEach(["Wide", "Action", "Reaction"], id: \.self) { Text($0) }
                            }
                            TextField("Original Hindi paragraph (up to 300 characters)", text: Binding(get: { s.p.voiceParagraph ?? "" }, set: { s.p.voiceParagraph = $0 }), axis: .vertical)
                            Button("Generate local Hindi WAV") {
                                let output = root.appendingPathComponent("Exports/Narration-\(UUID()).wav")
                                s.run(["voice", s.p.voiceParagraph ?? "", output.path, s.p.voiceStyle ?? "M1"], output: output) { ok in
                                    if ok { s.p.narrationWAV = output.path }
                                }
                            }.disabled((s.p.voiceParagraph ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            Picker("Hindi voice",selection: Binding(get:{ s.p.voiceStyle ?? "M1" },set:{ s.p.voiceStyle = $0 })) {
                                Text("Supertonic 3 · M1").tag("M1")
                                Text("Supertonic 3 · M3").tag("M3")
                            }
                            Picker("Cover duration",selection: Binding(get:{ s.p.coverFrames ?? 30 }, set:{s.p.coverFrames = $0})) {
                                Text("1.25 s · 30 frames").tag(30)
                                Text("0.5 s · 12 frames").tag(12)
                                Text("Legacy · 4 frames").tag(4)
                            }
                            asset("One-take Hindi WAV", Binding(get: { s.p.narrationWAV ?? "" }, set: { s.p.narrationWAV = $0 }), [.wav])
                            TextField("Scene end on WAV (seconds)", text: Binding(get: { s.p.scenes[s.index].beatEnd ?? "" }, set: { s.p.scenes[s.index].beatEnd = $0 }))
                            Text("Use cumulative end times. Narration starts with the cover. Captions start on the first moving shot. The final end must match the WAV.").font(.caption)
                        }
                        asset("Keyframe",Binding(get:{s.p.scenes[s.index].image},set:{s.p.scenes[s.index].setManualReference($0)}),[.image])
                        ContinuityPanel(studio:s)
                        TextField("Motion prompt",text:$s.p.scenes[s.index].prompt,axis:.vertical)
                        DisclosureGroup("Scene Style") {
                            ForEach(SceneStyle.allCases) { style in
                                Toggle(style.label, isOn:Binding(get:{s.p.scenes[s.index].styles?.contains(style) == true},set:{ enabled in
                                    var selected = s.p.scenes[s.index].styles ?? []
                                    if enabled { selected.insert(style) } else { selected.remove(style) }
                                    s.p.scenes[s.index].styles = selected
                                }))
                            }
                            if s.p.cinematicMythology == true || !(s.p.scenes[s.index].styles ?? []).isEmpty {
                                Text("Generation prompt").font(.caption)
                                Text(s.p.generationPrompt(s.p.scenes[s.index])).font(.caption).textSelection(.enabled)
                            }
                        }
                        Button("Open motion controls") { s.tab="Motion" }
                        Button("Draft all pending scenes") { s.startPendingDrafts() }
                        Text("One local job at a time. Completed matching drafts are skipped.").font(.caption)
                        Divider()
                        asset("Import footage",$s.p.scenes[s.index].video,[.movie])
                        Button("Open scene movie"){s.openMovie(s.p.scenes[s.index].video)}.disabled(s.p.scenes[s.index].video.isEmpty)
                        if s.p.cinematicMythology != true {
                        TextField("Hindi narration",text:$s.p.scenes[s.index].hindi,axis:.vertical)
                        asset("Narration audio",$s.p.scenes[s.index].voice,[.audio])
                        }
                        TextField("English caption",text:$s.p.scenes[s.index].caption,axis:.vertical)
                        Picker("Caption placement", selection: Binding(
                            get: { s.p.scenes[s.index].captionPosition ?? (s.p.cinematicMythology == true ? "upper" : "lower") },
                            set: { s.p.scenes[s.index].captionPosition = $0 }
                        )) {
                            Text("Upper middle").tag("upper")
                            Text("Upper left").tag("upper-left")
                            Text("Upper right").tag("upper-right")
                            Text("Lower middle").tag("lower")
                        }
                        TextField("Highlight a word or phrase", text: Binding(
                            get: { s.p.scenes[s.index].captionEmphasis ?? "" },
                            set: { s.p.scenes[s.index].captionEmphasis = $0 }
                        ))
                        Text("Match the exact English wording and place it away from faces and platform controls.").font(.caption)
                        Divider()
                        asset("Project cover",$s.p.cover,[.image]);asset("Music",$s.p.music,[.audio])
                        if !s.p.music.isEmpty {
                            TextField("Music credit or license",text:$s.p.rights)
                            Toggle("Lower music during narration", isOn:Binding(get:{s.p.cinematicMythology == true || (s.p.duckMusic ?? true)},set:{s.p.duckMusic=$0})).disabled(s.p.cinematicMythology == true)
                        }
                    }.padding()}.frame(minWidth:320).disabled(s.busy)
                    VStack {
                        ZStack {
                            Color.black
                            VStack(spacing: 12) {
                                Image(systemName: "film").font(.largeTitle)
                                if let path = s.lastMovie {
                                    Text(URL(fileURLWithPath:path).lastPathComponent).font(.caption).lineLimit(2)
                                    Button("Open latest movie") { s.openMovie(path) }
                                } else {
                                    Text("Open saved clips from Generation").font(.caption)
                                }
                            }.foregroundStyle(.white).multilineTextAlignment(.center).padding(12)
                            if s.showCaptionGuide {
                                GeometryReader { geo in
                                    Rectangle().strokeBorder(.yellow, style:StrokeStyle(lineWidth:1,dash:[5,4]))
                                        .frame(width:geo.size.width*0.76,height:geo.size.height*0.63)
                                        .position(x:geo.size.width*0.46,y:geo.size.height*0.465)
                                }.allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }.aspectRatio(9.0/16.0,contentMode:.fit)
                        Toggle("Caption-safe guide",isOn:$s.showCaptionGuide)
                        Text("9:16  ·  1080 × 1920 export").font(.caption)}.frame(width:200)
                }.padding().tabItem{Text("Scenes")}.tag("Scenes")
                GenerationPanel(studio: s).tabItem{Text("Generation")}.tag("Generation")
                VStack(alignment:.leading){
                    DatePicker("Draft generation",selection:$s.date).environment(\.timeZone,TimeZone(identifier:s.zone) ?? .current)
                    TextField("IANA time zone",text:$s.zone)
                    HStack{ForEach(Destination.allCases,id:\.self){d in Toggle(d.rawValue,isOn:Binding(get:{s.targets.contains(d)},set:{if $0{s.targets.insert(d)}else{s.targets.remove(d)}}))}}
                    Text("Destinations are planning labels. Publishing is disconnected. Schedules are paused in this preview.").font(.caption)
                    Button("Queue selected scene"){s.enqueue(s.date,s.zone,Destination.allCases.filter{s.targets.contains($0)})}
                    List{ForEach($s.jobs){$j in VStack(alignment:.leading){HStack{Text(j.project.name);Text(j.date.formatted());Text(j.zone)
                        Picker("Status",selection:$j.status){ForEach(["Draft","Ready","Failed","Cancelled","Running"],id:\.self){Text($0)}}.disabled(j.status=="Running").onChange(of:j.status){s.persist()}
                        Button("Cancel draft"){j.status="Cancelled";s.persist()}.disabled(j.status=="Running")}
                        Text(j.shot.prompt);Text(j.targets.map(\.rawValue).joined(separator:", ")+"  "+j.result).font(.caption)}}}
                }.padding().tabItem{Text("Schedule")}.tag("Schedule")
                AuditPanel().tabItem{Text("Pre-publish audit")}.tag("Pre-publish audit")
            }
            HStack{if let b=s.batch {Text("Remaining after this shot: " + String(b.1.count)).font(.caption)}; Text(s.message).textSelection(.enabled).lineLimit(2);Spacer();if s.busy{ProgressView().controlSize(.small);Button("Cancel operation"){s.cancel()}}}
        }.padding(14).frame(minWidth:980,idealWidth:1140,minHeight:665,idealHeight:770)
        .onAppear{
            if let model = ProcessInfo.processInfo.environment["MAS_FAST_MODEL"] {UserDefaults.standard.set(model, forKey:"fastModel")}
            if let reviews = ProcessInfo.processInfo.environment["MAS_REVIEW_FOLDER"] {
                s.reviewDirectory = reviews
                UserDefaults.standard.set(reviews, forKey:"reviewDirectory")
                s.tab="Cuts"
            }
            if let path=ProcessInfo.processInfo.environment["DHARMA_OPEN_PROJECT"] {s.load(URL(fileURLWithPath:path)); s.tab="Scenes"}
            if ProcessInfo.processInfo.environment["MAGICASTRA_OPEN_CONCEPTKIT"] == "1" { s.tab = "ConceptKit" }}
    }
}
@main struct MagicAstra:App {
    init() {
        let args = CommandLine.arguments
        if args.count == 3, args[1] == "--test-continuity" {
            do { try ContinuityTest.check(args[2]); exit(0) }
            catch { print(error.localizedDescription); exit(1) }
        }
        if args.count == 3, args[1] == "--test-studio" {
            do { try StudioTest.check(args[2]); exit(0) }
            catch { print(error.localizedDescription); exit(1) }
        }
        if args.count == 3, args[1] == "--source-detail" {
            do {
                let (_, data) = try SourceDetail.inspect(URL(fileURLWithPath: args[2]))
                FileHandle.standardOutput.write(data)
                exit(0)
            } catch {
                print(error.localizedDescription)
                exit(1)
            }
        }
        if args.count == 3, args[1] == "--audit" {
            do {
                let report = try AuditReport.read(URL(fileURLWithPath: args[2]))
                print(report.status(reviewed: 0, hold: report.hold))
                if let detail = report.detail {
                    for line in [detail.output, detail.summary] + detail.groups + [detail.advice] { print(line) }
                }
                for observation in report.opening ?? [] { print(observation) }
                if let issue = report.error { print(issue) }
                exit(report.checks?.allSatisfy(\.passed) == true ? 0 : 1)
            } catch {
                print(error.localizedDescription)
                exit(1)
            }
        }
    }
    var body:some Scene {Window("MAS Studio",id:"studio"){Editor()}.defaultSize(width:1140,height:770)}}
