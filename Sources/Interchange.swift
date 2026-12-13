import Foundation
import AppKit
import JavaScriptCore
import UniformTypeIdentifiers

enum Upstream {
    // Only run the bundled MIT module. User prompts cross the JS boundary as values.
    static func settings(prompt:String,seed:Int,frames:Int) throws -> Data {
        let url=resources.appendingPathComponent("Integration/Upstream/wan2gpCatalog.js")
        guard FileDigest.sha256(url.path)=="a4532d06dd1f7ecc8b2d7a25c9559d9cdc809cb6c8f4dce4f3342f3086506332",
              let ctx=JSContext(), !prompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              prompt.unicodeScalars.count<=3000, (0...2147483647).contains(seed) else {
            throw NSError(domain:"MAS",code:1,userInfo:[NSLocalizedDescriptionKey:"Verify the catalog, seed and prompt length (1 to 3,000 characters)."])
        }
        let source=try String(contentsOf:url,encoding:.utf8)
        ctx.evaluateScript("var module={exports:{}};\n"+source)
        let function=ctx.evaluateScript("(function(p){const a=module.exports;return a.buildWan2gpSettings(a.getModelById('wan2gp:wan22-t2v'),p);})")
        let args:[String:Any]=["prompt":prompt,"seed":seed,"video_length":frames,"aspect_ratio":"9:16"]
        guard let obj=function?.call(withArguments:[args])?.toDictionary(),ctx.exception==nil,
              obj["model_type"] as? String=="t2v_2_2",obj["prompt"] as? String==prompt else {throw CocoaError(.fileReadCorruptFile)}
        return try JSONSerialization.data(withJSONObject:obj,options:[.prettyPrinted,.sortedKeys])
    }
}

extension Studio {
    func exportSettings() {
        let scene=p.scenes[index]
        let dialog=NSSavePanel()
        dialog.title="Export Wan2GP text settings"
        dialog.message="Wan 2.2 14B text-to-video · 9×16. Includes the prompt, seed and frame count. The receiving engine uses its own defaults. Reference images stay here."
        dialog.allowedContentTypes=[.json]
        dialog.nameFieldStringValue="settings.json"
        do {
            let data=try Upstream.settings(prompt:p.generationPrompt(scene),seed:settings.seed,frames:settings.frames)
            guard dialog.runModal() == .OK, let out=dialog.url else {return}
            try data.write(to:out,options:.atomic)
            message="Saved Wan2GP text settings on this Mac."
        } catch {message=error.localizedDescription}
    }
}
