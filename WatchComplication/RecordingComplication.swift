import SwiftUI
import WidgetKit

private struct RecordingEntry: TimelineEntry {
    let date: Date
}

private struct RecordingProvider: TimelineProvider {
    func placeholder(in context: Context) -> RecordingEntry { RecordingEntry(date: .now) }

    func getSnapshot(in context: Context, completion: @escaping (RecordingEntry) -> Void) {
        completion(RecordingEntry(date: .now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<RecordingEntry>) -> Void) {
        completion(Timeline(entries: [RecordingEntry(date: .now)], policy: .never))
    }
}

private struct RecordingFace: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch family {
            case .accessoryInline, .accessoryRectangular:
                Label("录音", systemImage: "mic.fill")
            case .accessoryCorner:
                Image(systemName: "mic.fill").widgetLabel { Text("录音") }
            default:
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: "mic.fill")
                }
            }
        }
        .widgetAccentable()
        .containerBackground(.clear, for: .widget)
        .widgetURL(RecordingLink.start)
    }
}

@main
struct RecordingComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LingoTrailRecord", provider: RecordingProvider()) { _ in
            RecordingFace()
        }
        .configurationDisplayName("快速录音")
        .description("轻点开始录音，录音中轻点返回控制。")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline, .accessoryRectangular])
    }
}
