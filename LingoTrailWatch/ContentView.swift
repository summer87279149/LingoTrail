import SwiftUI

struct ContentView: View {
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    let recorder: WatchRecorderController

    init(recorder: WatchRecorderController = WatchRecorderController()) {
        self.recorder = recorder
    }

    var body: some View {
        Group {
            if recorder.isRecordingStealthActive {
                stealthBlackoutView
            } else {
                activeControlsView
            }
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onChange(of: isLuminanceReduced, initial: true) { _, reduced in
            recorder.updateLuminanceReduced(reduced)
        }
    }

    private var stealthBlackoutView: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()

            if !isLuminanceReduced {
                VStack(spacing: 6) {
                    Circle()
                        .fill((recorder.isSilenceDormant ? Color.orange : Color.red).opacity(0.30))
                        .frame(width: 6, height: 6)
                    Text(recorder.isSilenceDormant ? "静音休眠中 · 轻点唤醒" : "录音中 · 轻点唤醒")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.18))
                }
            }

            // Support Apple Watch Double Tap hand gesture to silently bookmark without waking the screen
            Button {
                recorder.addBookmark(keepStealth: true)
            } label: {
                EmptyView()
            }
            .buttonStyle(.plain)
            .opacity(0.001)
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .handGestureShortcut(.primaryAction)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            recorder.wakeControlsTemporarily()
        }
        .toolbar(.hidden, for: .navigationBar)
        .persistentSystemOverlays(.hidden)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在省电黑屏录音，轻点唤醒控制按钮")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("watch-stealth-screen")
    }

    private var activeControlsView: some View {
        ScrollView {
            VStack(spacing: 9) {
                indicatorBar

                switch recorder.phase {
                case .idle:
                    Button {
                        recorder.startNewSession()
                    } label: {
                        Label("开始录音", systemImage: "record.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .tint(.red)
                    .handGestureShortcut(.primaryAction)
                    .accessibilityIdentifier("watch-start")

                    Toggle(
                        "无人说话跳过",
                        isOn: Binding(
                            get: { recorder.skipSilenceEnabled },
                            set: { recorder.setSkipSilenceEnabled($0) }
                        )
                    )
                    .font(.caption2)
                    .accessibilityIdentifier("watch-skip-silence-toggle")

                    Text(
                        recorder.skipSilenceEnabled
                            ? "无人说话自动略过并保留前1.5秒 · 黑屏省电"
                            : "全程连续录音 · 开始后自动黑屏省电"
                    )
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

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
                        .handGestureShortcut(.primaryAction)
                        .accessibilityIdentifier("watch-bookmark")
                    }

                    Button {
                        recorder.enterStealthNow()
                    } label: {
                        Label("立即黑屏省电", systemImage: "moon.fill")
                            .font(.caption)
                            .frame(maxWidth: .infinity)
                    }
                    .tint(.gray)
                    .accessibilityIdentifier("watch-blackout")

                    Button(role: .destructive) {
                        recorder.stopSession()
                    } label: {
                        Label("结束", systemImage: "stop.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("watch-stop")

                    Toggle(
                        "跳过静音",
                        isOn: Binding(
                            get: { recorder.skipSilenceEnabled },
                            set: { recorder.setSkipSilenceEnabled($0) }
                        )
                    )
                    .font(.caption2)
                    .accessibilityIdentifier("watch-skip-silence-live-toggle")

                case .paused, .interrupted:
                    Button {
                        recorder.resume()
                    } label: {
                        Label("继续", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .tint(.green)
                    .handGestureShortcut(.primaryAction)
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
        VStack(spacing: 3) {
            HStack(spacing: 6) {
                Circle()
                    .fill(indicatorColor)
                    .frame(width: 8, height: 8)
                Text(indicatorTitle)
                    .font(.caption.weight(.semibold))
            }
            if recorder.phase != .idle {
                Text(formattedDuration(recorder.elapsedMs))
                    .font(.system(.title3, design: .monospaced).weight(.semibold))
                if recorder.skippedSilenceMs >= 1_000 {
                    Text("已省电跳过 \(formattedDuration(recorder.skippedSilenceMs))")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
            if recorder.isActivelyRecording {
                Text("几秒后自动全黑省电")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("watch-indicator")
    }

    private var indicatorColor: Color {
        switch recorder.phase {
        case .idle: .gray
        case .recording: recorder.isSilenceDormant ? .orange : .red
        case .paused: .orange
        case .interrupted: .yellow
        }
    }

    private var indicatorTitle: String {
        switch recorder.phase {
        case .idle: "日常对话录音"
        case .recording: recorder.isSilenceDormant ? "静音休眠中" : "正在录音"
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
