import Foundation
import SwiftUI
import AppKit
import Combine

private enum PreviewFrame {
    static func jpeg(_ file:URL,strip:Bool) -> Data? {
        guard let local=LocalReview.movie(file.path) else { return nil }
        let proc=Process(), pipe=Pipe()
        proc.executableURL=URL(fileURLWithPath:"/opt/homebrew/bin/ffmpeg")
        let filter=strip ? "select=not(mod(n\\,4)),scale=120:210,tile=5x1:padding=3:color=black" : "scale=108:192:force_original_aspect_ratio=decrease"
        proc.arguments=["-v","error","-nostdin","-threads","2","-protocol_whitelist","file","-f","mov","-i",local.path,"-an","-vf",filter,"-frames:v","1","-f","image2pipe","-c:v","mjpeg","-q:v","3","pipe:1"]
        proc.standardOutput=pipe
        proc.standardError=FileHandle.nullDevice
        do {try proc.run()} catch {return nil}
        let data=pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return proc.terminationStatus==0 ? data : nil
    }
}
private final class PreviewLoader: ObservableObject {
    @Published var frame:NSImage?
}
struct Filmstrip: View {
    let file:URL
    let strip:Bool
    @StateObject private var loader=PreviewLoader()
    var body:some View {
        ZStack {
            RoundedRectangle(cornerRadius:9).fill(Color.black.opacity(0.85))
            if let image=loader.frame {
                Image(nsImage:image).resizable().aspectRatio(contentMode:.fit)
            }
            if !strip {
                Image(systemName:"play.fill").font(.headline).foregroundStyle(.white).padding(8).background(Color.black.opacity(0.55),in:Circle())
            }
        }.clipShape(RoundedRectangle(cornerRadius:9))
         .task(id:file) {
             loader.frame=nil
             let url=file, wide=strip
             let data=await Task.detached(priority:.utility) { PreviewFrame.jpeg(url,strip:wide) }.value
             if !Task.isCancelled, let bytes=data { loader.frame=NSImage(data:bytes) }
         }
    }
}
