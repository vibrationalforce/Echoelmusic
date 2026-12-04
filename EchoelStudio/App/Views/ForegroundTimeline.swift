import SwiftUI

/// Release the display schedule while its window is in the background.
struct ForegroundTimeline<Schedule: TimelineSchedule, Content: View>: View {
    @Environment(\.scenePhase) private var phase
    let schedule: Schedule
    let content: (TimelineView<Schedule, Content>.Context) -> Content

    init(_ schedule: Schedule, @ViewBuilder content: @escaping (TimelineView<Schedule, Content>.Context) -> Content) {
        self.schedule = schedule
        self.content = content
    }

    var body: some View {
        if phase != .background { TimelineView(schedule, content: content) }
    }
}
