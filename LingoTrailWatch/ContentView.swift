import SwiftUI

struct ContentView: View {
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @State private var showsOptions = false
    let recorder: WatchRecorderController

    var body: some View {
        Group {
            if recorder.isRecordingStealthActive {
                blackout
            } else {
                VStack(spacing: 5) {
                    HStack {
                        Label(status, systemImage: recorder.isActivelyRecording ? "waveform" : "mic.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(recorder.isActivelyRecording ? .red : .secondary)
                        Spacer()
                        Button { showsOptions = true } label: {
                            Image(systemName: "ellipsis").padding(5)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("watch-options")
                    }
                    if recorder.phase == .idle {
                        Button {
                            recorder.startNewSession()
                        } label: {
                            Label(recorder.isFinishing ? "正在保存" : "开始录音", systemImage: "record.circle")
                                .frame(maxWidth: .infinity)
                        }
                        .tint(.red)
                        .disabled(recorder.isFinishing)
                        .handGestureShortcut(.primaryAction)
                        .accessibilityIdentifier("watch-start")

                        if let message = recorder.statusMessage {
                            Text(message).font(.caption2).multilineTextAlignment(.center)
                        } else if recorder.pendingCount > 0 {
                            Text("\(recorder.pendingCount) 段待传手机").font(.caption2).foregroundStyle(.secondary)
                        }
                    } else {
                        Text(duration)
                            .font(.system(.title2, design: .rounded).weight(.semibold))
                            .monospacedDigit()
                        Button {
                            recorder.stopSession()
                        } label: {
                            Label("结束录音", systemImage: "stop.fill").frame(maxWidth: .infinity)
                        }
                        .tint(.red)
                        .disabled(recorder.isFinishing)
                        .accessibilityIdentifier("watch-stop")

                        if recorder.isActivelyRecording {
                            HStack(spacing: 6) {
                                Button { recorder.pause() } label: { Label("暂停", systemImage: "pause.fill") }
                                    .accessibilityIdentifier("watch-pause")
                                Button { recorder.addBookmark() } label: {
                                    Label("标记", systemImage: "bookmark.fill")
                                }
                                .handGestureShortcut(.primaryAction)
                                .accessibilityIdentifier("watch-bookmark")
                            }
                            .font(.caption2)
                            .controlSize(.small)
                        } else {
                            Button { recorder.resume() } label: { Label("继续录音", systemImage: "play.fill") }
                                .disabled(recorder.isFinishing)
                                .controlSize(.small)
                                .handGestureShortcut(.primaryAction)
                                .accessibilityIdentifier("watch-resume")
                        }
                    }
                }
                .padding(.horizontal, 4)

            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .onChange(of: isLuminanceReduced, initial: true) { _, reduced in
            recorder.updateLuminanceReduced(reduced)
        }
        .onOpenURL { url in
            guard url == RecordingLink.start else { return }
            showsOptions = false
            recorder.openFromWatchFace()
        }
        .sheet(isPresented: $showsOptions) {
            NavigationStack {
                List {
                    Toggle("跳过静音", isOn: Binding(
                        get: { recorder.skipSilenceEnabled },
                        set: { recorder.setSkipSilenceEnabled($0) }
                    ))
                    if recorder.isActivelyRecording {
                        Button("立即黑屏") {
                            showsOptions = false
                            recorder.enterStealthNow()
                        }
                    }
                    if recorder.pendingCount > 0 {
                        Button("传到手机（\(recorder.pendingCount) 段）") { recorder.manualSync() }
                    }
                    if let message = recorder.statusMessage { Text(message).font(.caption2) }
                    ForEach(recorder.corruptedSegments) { segment in
                        Button("丢弃损坏片段", role: .destructive) { recorder.discardCorrupted(segment.id) }
                    }
                }
                .navigationTitle("录音选项")
            }
        }
        .onChange(of: recorder.isRecordingStealthActive) { _, active in
            if active { showsOptions = false }
        }
    }

    private var blackout: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Button { recorder.addBookmark(keepStealth: true) } label: { Color.clear.frame(width: 1, height: 1) }
                .buttonStyle(.plain)
                .frame(width: 1, height: 1)
                .opacity(0.001)
                .handGestureShortcut(.primaryAction)
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .onTapGesture { recorder.wakeControlsTemporarily() }
        .toolbar(.hidden, for: .navigationBar)
        .persistentSystemOverlays(.hidden)
        .accessibilityIdentifier("watch-stealth-screen")
    }

    private var duration: String {
        let seconds = recorder.elapsedMs / 1000
        return String(format: "%02lld:%02lld", seconds / 60, seconds % 60)
    }

    private var status: String {
        switch recorder.phase {
        case .idle: "录音"
        case .recording: recorder.isSilenceDormant ? "等待说话" : "正在录音"
        case .paused: "已暂停"
        case .interrupted: "录音中断"
        }
    }
}
