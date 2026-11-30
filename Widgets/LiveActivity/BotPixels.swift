import SwiftUI

nonisolated struct PixelShape: Shape {
    let rects: [CGRect]
    /// Device-independent size of one square of the grid.
    let square: CGFloat
    var origin: CGPoint = .zero

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for pixel in rects {
            path.addRect(CGRect(
                x: origin.x + pixel.minX * square,
                y: origin.y + pixel.minY * square,
                width: pixel.width * square,
                height: pixel.height * square
            ))
        }
        return path
    }
}

/// Who's at work, on the card's dark ground or the Island's black: the bot in
/// its pose (`BotPose`, the server's `BotMark::Pose`), the scene the web
/// draws, in place of the bot. The bot is on its paper and the things it
/// works with on white, with black lines, as the web's sticker. `line` draws
/// only the lines, in `color`, for Always-On and for a card gone quiet. In a
/// person's chat (`logo`) Chat with Work's logo stands in its place, in its
/// own white and black, with no poses, since the words say the state.
///
/// From `smallBelow` down it's the bot alone with its eyes (the pose's
/// `small` frames): the scene needs the Lock Screen's bot to read.
///
/// It holds the pose's first frame, on the Lock Screen and in the Dynamic
/// Island alike: a Live Activity is archived and redrawn only when its content
/// changes, so a `TimelineView` stepping through frames froze on whichever
/// frame was showing when the system archived it (checked on the iOS 27.2
/// simulator, Island pictures 0.3 seconds apart all the same).
struct BotMark: View {
    enum Mode { case solid, line }

    var pose: String
    var size: CGFloat
    var mode: Mode = .solid
    /// The bot's paper when solid, the lines when `line`.
    var color: Color = .white
    var logo = false
    /// Which frame it holds, from the first: bots side by side each hold
    /// another, so they don't look as one.
    var lead = 0
    @Environment(\.displayScale) private var scale

    /// The scene draws only on marks this tall or more: the Lock Screen's
    /// and the expanded Island's bot (42 2/3pt), never the compact Island's.
    static let smallBelow: CGFloat = 42

    /// Whole device pixels a square, so edges stay sharp: 8 at 42 2/3pt on @3x.
    static func square(for size: CGFloat, scale: CGFloat) -> CGFloat {
        max((size * scale / 16).rounded(), 1) / scale
    }

    /// How many squares wide the mark is at this size: the scene's width, or
    /// the bot's 16 where it draws alone.
    static func columns(pose: String, size: CGFloat, logo: Bool = false) -> Int {
        guard !logo, size >= smallBelow else { return 16 }
        return BotPoses.bundled.pose(pose)?.width ?? 16
    }

    private var square: CGFloat { Self.square(for: size, scale: scale) }

    private var frames: [BotPose.Frame] {
        let poses = BotPoses.bundled
        return (poses.pose(pose) ?? poses.pose("thinking"))?.frames(small: size < Self.smallBelow) ?? []
    }

    var body: some View {
        let side = square * 16
        ZStack(alignment: .topLeading) {
            if logo {
                Image("Mark").resizable().scaledToFit().frame(width: side, height: side)
            } else if !frames.isEmpty {
                frame(frames[lead % frames.count])
            }
        }
        .frame(width: CGFloat(Self.columns(pose: pose, size: size, logo: logo)) * square, height: side, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func frame(_ frame: BotPose.Frame) -> some View {
        switch mode {
        case .solid:
            ZStack(alignment: .topLeading) {
                PixelShape(rects: BotPoses.bundled.bubble, square: square).fill(color)
                PixelShape(rects: frame.under, square: square).fill(.white)
                PixelShape(rects: frame.paper, square: square).fill(color)
                PixelShape(rects: frame.white, square: square).fill(.white)
                PixelShape(rects: frame.faded, square: square).fill(.black.opacity(0.3))
                PixelShape(rects: frame.ink, square: square).fill(.black)
            }
        case .line:
            ZStack(alignment: .topLeading) {
                PixelShape(rects: frame.faded, square: square).fill(color.opacity(0.3))
                PixelShape(rects: frame.ink, square: square).fill(color)
            }
        }
    }
}
