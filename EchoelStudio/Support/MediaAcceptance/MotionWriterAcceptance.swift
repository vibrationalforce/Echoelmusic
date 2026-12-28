import EchoelCore
import Foundation

/// Runs in the disposable iOS media-probe target. MotionWriter independently
/// verifies the H.264 format, every presentation timestamp, silence and flashes.
enum MotionWriterAcceptance {
    private enum Failure: Error { case cache, timing, mutation, invalidPlan, cancellation }

    static func run(in root: URL) async throws {
        let writer = MotionWriter()
        let fm = FileManager.default
        var plan = MotionGuide()
        guard plan.frameCount == 384, plan.frames(for: 1) == 96..<192 else { throw Failure.timing }
        let first = try await writer.render(plan) { _, _ in }
        defer { try? fm.removeItem(at: first) }
        guard await writer.reusedShots.isEmpty else { throw Failure.cache }
        let snapshot = try Data(contentsOf: first)
        plan.stage.shots[1].take = .b
        let changed = try await writer.render(plan) { _, _ in }
        defer { try? fm.removeItem(at: changed) }
        guard await writer.reusedShots == Set([0, 2, 3]) else { throw Failure.cache }
        let isolated = try await writer.render(plan, shot: 1) { _, _ in }
        defer { try? fm.removeItem(at: isolated) }
        guard await writer.reusedShots == Set([1]) else { throw Failure.cache }

        // Keep the take, pose and every other shot identical. The reference
        // moves only the camera and returns it to centre on the final frame.
        plan.stage.shots[1].track = .init(target: .camera, frames: 96, keys: [
            [0, 1000, 5000], [36, 1000, 5000], [48, 7500, 5000], [60, 1000, 5000], [95, 1000, 5000]
        ])
        let reviewed = try MotionGuide.read(plan.encoded())
        guard reviewed == plan else { throw Failure.mutation }
        let tracked = try await writer.render(reviewed, shot: 1) { _, _ in }
        defer { try? fm.removeItem(at: tracked) }
        guard await writer.reusedShots.isEmpty else { throw Failure.cache }

        let cancelled = Task { [plan] in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await writer.render(plan) { _, _ in }
        }
        do {
            let unexpected = try await cancelled.value
            try? fm.removeItem(at: unexpected)
            throw Failure.cancellation
        } catch is CancellationError {}
        do {
            let unexpected = try await writer.render(plan, shot: 4) { _, _ in }
            try? fm.removeItem(at: unexpected)
            throw Failure.invalidPlan
        } catch MotionWriter.Failure.invalid {}

        // Render the complete Stack short after the same staging-only exchange as the editor.
        var short = MotionGuide()
        short.stage.performer = .stack
        short.stage.concept = "Flight Home"
        guard let proposal = short.stage.shortPlans().first else { throw Failure.invalidPlan }
        short.stage = proposal.stage
        let stack = try MotionGuide.read(short.encoded())
        guard stack.stage.performer == .stack, stack.stage.shots == short.stage.shots,
              stack.stage.concept.isEmpty, stack.frameCount == 384 else { throw Failure.mutation }
        let stacked = try await writer.render(stack) { _, _ in }
        defer { try? fm.removeItem(at: stacked) }
        guard await writer.reusedShots.isEmpty else { throw Failure.cache }

        guard first != changed, first != isolated, changed != isolated,
              try Data(contentsOf: first) == snapshot else { throw Failure.mutation }
        try fm.copyItem(at: first, to: root.appendingPathComponent("motion-original.mp4"))
        try fm.copyItem(at: changed, to: root.appendingPathComponent("motion-guide.mp4"))
        try fm.copyItem(at: isolated, to: root.appendingPathComponent("motion-shot-2.mp4"))
        try fm.copyItem(at: tracked, to: root.appendingPathComponent("motion-path-2.mp4"))
    }
}
