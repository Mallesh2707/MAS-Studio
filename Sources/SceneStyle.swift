import Foundation

enum SceneStyle: String, Codable, CaseIterable, Identifiable {
    case combat, blood, romance, elegance
    var id: Self { self }
    var label: String {
        switch self {
        case .combat: return "Cinematic combat"
        case .blood: return "Light, stylized blood"
        case .romance: return "Adult romance"
        case .elegance: return "Elegant adult styling"
        }
    }
    var guidance: String {
        switch self {
        case .combat: return "Stage a fictional cinematic fight with readable character movement."
        case .blood: return "Use a small amount of stylized theatrical blood with restrained detail."
        case .romance: return "Portray mutual affection between consenting adults through subtle, non-explicit gestures."
        case .elegance: return "Emphasize the adult characters’ elegance through posture, expression and lighting."
        }
    }
}
extension Shot {
    var resolvedPrompt: String {
        let selected = SceneStyle.allCases.filter { styles?.contains($0) == true }
        guard !selected.isEmpty else { return prompt }
        let instructions = selected.map(\.guidance) + ["Preserve the established faces, costumes and setting."]
        return ([prompt] + instructions).joined(separator:"\n")
    }
}

extension Project {
    func generationPrompt(_ shot: Shot) -> String {
        let conceptNotes: [String?] = [seriesVisualDirection.map { "Visual continuity: " + $0 }, episodePrompt.map { "Episode context, not a separate requested shot: " + $0 }]
        let setup = [shot.resolvedPrompt] + conceptNotes.compactMap { $0 }.filter { !$0.hasSuffix(": ") }
        guard cinematicMythology == true else { return setup.joined(separator: "\n") }
        let composition: String
        switch shot.shotRole {
        case "Wide": composition = "Establish the terrain and the characters’ relative positions in a wide composition."
        case "Reaction": composition = "Frame the witness and hold on a readable physical response to the preceding action."
        default: composition = "Frame one clear physical action and its immediate consequence."
        }
        return (setup + [composition,
                "Anchor the scene to the supplied keyframe. Preserve faces, wardrobe, props and geography. Show character movement beyond a camera zoom. Use natural light, tactile materials and subtle environmental motion appropriate to the setting."]).joined(separator: "\n")
    }
}
