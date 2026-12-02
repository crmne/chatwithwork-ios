import CoreGraphics
import Foundation

/// A bot at work, as the Rails app draws it (`BotMark::Pose`): one of nine
/// little scenes in the bot mark's pixel style, the bot with the thing it
/// works with in front of it, in whole frames shown `pace` seconds each.
/// The squares come from the server's own `BotMark::Pose.export`, bundled as
/// `Widgets/LiveActivity/BotPoses.json` by `script/bot-poses`, so the Live
/// Activity draws exactly what the web draws. Never edit the JSON by hand.
nonisolated struct BotPose: Equatable, Sendable {
    /// One whole frame: its squares of each kind, as rectangles in the bot's
    /// grid (16 rows, `width` columns).
    nonisolated struct Frame: Equatable, Sendable {
        /// Ink, black in both themes.
        var ink: [CGRect] = []
        /// The bot's paper: its colour, white for the assistant.
        var paper: [CGRect] = []
        /// A thing's paper, always white.
        var white: [CGRect] = []
        /// Faded ink, black at 30%.
        var faded: [CGRect] = []
        /// Squares outside the bubble a thing covers, drawn white under the
        /// frame so smooth scaling leaves no seam between them.
        var under: [CGRect] = []
    }

    let name: String
    /// Seconds each frame shows; nil for a still pose (done, failed).
    let pace: Double?
    /// How wide the scene is, in the bot's squares (16 is the bot alone).
    let width: Int
    let frames: [Frame]
    /// The bot alone with its eyes, for marks too small for the scene.
    let small: [Frame]

    func frames(small: Bool) -> [Frame] { small ? self.small : frames }
}

/// Every pose, the bot's bubble under them, and which step or state draws
/// which, as the server says.
nonisolated struct BotPoses: Sendable {
    static let fileName = "BotPoses"

    let source: String
    let side: Int
    /// The bot's own squares (outline, eyes, inside), filled with its paper
    /// under every frame.
    let bubble: [CGRect]
    let steps: [String: String]
    let states: [String: String]
    let poses: [String: BotPose]

    /// The bundled set, read once. Empty if the file is missing, so a broken
    /// bundle draws nothing rather than crashing a widget.
    static let bundled: BotPoses = {
        guard let url = Bundle.main.url(forResource: fileName, withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let poses = try? BotPoses(json: data) else { return .empty }
        return poses
    }()

    static let empty = BotPoses(source: "", side: 16, bubble: [], steps: [:], states: [:], poses: [:])

    init(source: String, side: Int, bubble: [CGRect], steps: [String: String], states: [String: String], poses: [String: BotPose]) {
        self.source = source
        self.side = side
        self.bubble = bubble
        self.steps = steps
        self.states = states
        self.poses = poses
    }

    init(json: Data) throws {
        let file = try JSONDecoder().decode(File.self, from: json)
        source = file.source
        side = file.side
        bubble = Self.rects(file.bubble)
        steps = file.steps
        states = file.states
        poses = Dictionary(uniqueKeysWithValues: file.poses.map { name, pose in
            (name, BotPose(name: name, pace: pose.pace, width: pose.width, frames: pose.frames.map(Self.frame), small: pose.small.map(Self.frame)))
        })
    }

    func pose(_ name: String) -> BotPose? { poses[name] }

    private nonisolated struct File: Decodable {
        nonisolated struct Pose: Decodable {
            let pace: Double?
            let width: Int
            let frames: [[String: String]]
            let small: [[String: String]]
        }

        let source: String
        let side: Int
        let bubble: String
        let steps: [String: String]
        let states: [String: String]
        let poses: [String: Pose]
    }

    private static func frame(_ paths: [String: String]) -> BotPose.Frame {
        BotPose.Frame(
            ink: rects(paths["#"]),
            paper: rects(paths["o"]),
            white: rects(paths["w"]),
            faded: rects(paths["f"]),
            under: rects(paths["under"])
        )
    }

    /// `M<x> <y>h<w>v<h>h-<w>z`, repeated: every shape is a run of squares.
    static func rects(_ path: String?) -> [CGRect] {
        guard let path else { return [] }
        return path.split(separator: "z").compactMap { shape in
            let numbers = shape.split { "Mhv ".contains($0) }.compactMap { Double($0) }
            guard numbers.count >= 4 else { return nil }
            return CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
        }
    }
}
