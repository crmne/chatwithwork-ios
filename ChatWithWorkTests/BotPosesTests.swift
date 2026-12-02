import Foundation
import Testing
@testable import ChatWithWork

/// The Live Activity's poses are the server's own squares (`BotMark::Pose`),
/// bundled by `script/bot-poses`: these read that file from the checkout.
@Suite("Bot poses")
struct BotPosesTests {
    private static let file = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Widgets/LiveActivity/BotPoses.json")

    private func poses() throws -> BotPoses {
        try BotPoses(json: Data(contentsOf: Self.file))
    }

    @Test("all nine poses come from the server's export")
    func nine() throws {
        let poses = try poses()
        #expect(poses.source.contains("BotMark::Pose.export"))
        #expect(Set(poses.poses.keys) == ["thinking", "searching", "reading", "using", "writing", "planning", "asking", "done", "failed"])
        #expect(poses.side == 16)
        #expect(!poses.bubble.isEmpty)
    }

    @Test("the steps map onto poses as the server maps them")
    func steps() throws {
        let poses = try poses()
        #expect(poses.steps == OpenRoad.stepPoses)
        #expect(poses.states["waiting"] == "asking")
        #expect(poses.states["failed"] == "failed")
        for pose in Set(poses.steps.values).union(poses.states.values) {
            #expect(poses.pose(pose) != nil, "\(pose)")
        }
    }

    @Test("every frame fits the 16-row grid and its pose's width, and moving poses have a pace")
    func frames() throws {
        for pose in try poses().poses.values {
            #expect(!pose.frames.isEmpty)
            #expect(!pose.small.isEmpty)
            #expect(pose.frames.count == 1 || (pose.pace ?? 0) > 0, "\(pose.name)")
            for frame in pose.frames + pose.small {
                let squares = frame.ink + frame.paper + frame.white + frame.faded + frame.under
                #expect(!frame.ink.isEmpty)
                #expect(squares.allSatisfy { $0.minX >= 0 && $0.minY >= 0 && $0.maxY <= 16 && $0.maxX <= CGFloat(pose.width) }, "\(pose.name)")
            }
            for frame in pose.small {
                #expect((frame.ink + frame.paper + frame.white + frame.faded).allSatisfy { $0.maxX <= 16 }, "\(pose.name)")
            }
        }
    }

    @Test("the scenes are as the doc describes: reading a page, writing on a notepad, planning a list square by square")
    func scenes() throws {
        let poses = try poses()
        #expect(poses.pose("reading")?.frames.count == 2)
        #expect(poses.pose("writing")?.frames.count == 4)
        #expect(poses.pose("planning")?.frames.count == 8)
        #expect(poses.pose("planning")?.pace == 0.4)
        #expect(poses.pose("using")?.width == 22)
        #expect(poses.pose("done")?.pace == nil)
        // Reading fades the line it isn't on.
        #expect(poses.pose("reading")?.frames.allSatisfy { !$0.faded.isEmpty } == true)
    }

    @Test("path runs parse as rectangles")
    func runs() {
        #expect(BotPoses.rects("M1 2h14v1h-14zM0 3h1v1h-1z") == [CGRect(x: 1, y: 2, width: 14, height: 1), CGRect(x: 0, y: 3, width: 1, height: 1)])
        #expect(BotPoses.rects(nil).isEmpty)
    }
}
