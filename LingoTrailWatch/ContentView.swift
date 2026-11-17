import SwiftUI

struct ContentView: View {
    @State private var recorder = WatchRecorderController()

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                indicatorBar

                switch recorder.phase {
                case .idle:
                    Button {
                        recorder.startNewSession()
                    } label: {
                        Label("开始", systemImage: "record.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .tint(.red)
                    .accessibilityIdentifier("watch-start")

                case .recording:
                    HStack(spacing: 8) {
                        Button {
                            recorder.pause()
                        } label: {
                            Label("暂停", systemImage: "pause.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .accessibilityIdentifier("watch-pause")

                        Button {
                            recorder.addBookmark()
                        } label: {
                            Label("打点", systemImage: "bookmark.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .tint(.orange)
                        .accessibilityIdentifier("watch-bookmark")
                    }

                    Button(role: .destructive) {
                        recorder.stopSession()
                    } label: {
                        Label("结束", systemImage: "stop.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("watch-stop")

                case .paused, .interrupted:
                    Button {
                        recorder.resume()
                    } label: {
                        Label("继续", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .tint(.green)
                    .accessibilityIdentifier("watch-resume")

                    Button(role: .destructive) {
                        recorder.stopSession()
                    } label: {
                        Label("结束", systemImage: "stop.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("watch-stop")
                }

                if recorder.pendingCount > 0 {
                    Button {
                        recorder.manualSync()
                    } label: {
                        Text("待传手机：\(recorder.pendingCount) 段")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("watch-sync")
                }

                if let message = recorder.statusMessage {
                    Text(message)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                ForEach(recorder.corruptedSegments) { bad in
                    VStack(spacing: 4) {
                        Text("发现未完成的损坏录音碎片")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                        Button("丢弃损坏碎片", role: .destructive) {
                            recorder.discardCorrupted(bad.id)
                        }
                        .font(.caption2)
                        .accessibilityIdentifier("watch-discard-corrupted")
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
    }

    private var indicatorBar: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Circle()
                    .fill(indicatorColor)
                    .frame(width: 9, height: 9)
                Text(indicatorTitle)
                    .font(.caption.weight(.semibold))
            }
            Text(formattedDuration(recorder.elapsedMs))
                .font(.system(.title3, design: .monospaced).weight(.semibold))
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("watch-indicator")
    }

    private var indicatorColor: Color {
        switch recorder.phase {
        case .idle: .gray
        case .recording: .red
        case .paused: .orange
        case .interrupted: .yellow
        }
    }

    private var indicatorTitle: String {
        switch recorder.phase {
        case .idle: "待机 · 未在录音"
        case .recording: "正在录音"
        case .paused: "已暂停"
        case .interrupted: "录音已中断"
        }
    }

    private func formattedDuration(_ ms: Int64) -> String {
        let totalSeconds = Int(ms / 1000)
        let mins = totalSeconds / 60
        let secs = totalSeconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}

#Preview {
    ContentView()
}
