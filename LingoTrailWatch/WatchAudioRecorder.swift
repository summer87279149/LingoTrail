@preconcurrency import AVFoundation
import Foundation
import Observation
#if canImport(WatchKit)
import WatchKit
#endif

/// Serial background writer that converts microphone PCM buffers into 16 kHz mono 24 kbps AAC `.m4a`
/// and seamlessly rotates segments at 5 minutes (300,000 ms) or 15 MiB without dropping tap samples.
nonisolated private final class SegmentAudioPipeline: @unchecked Sendable {
    static let targetSampleRate: Double = 16_000.0
    static let targetBitRate: Int = 24_000
    static let tapBufferFrames: AVAudioFrameCount = 16_384
    static let defaultSegmentDurationMs: Int64 = 300_000
    static let rotateSizeThresholdBytes: Int64 = 15 * 1024 * 1024
    static let fileSizeCheckIntervalFrames: Int64 = 16_000 * 60

    struct SealedOutput: Sendable {
        let segmentId: String
        let sessionId: String
        let index: Int
        let startMs: Int64
        let endMs: Int64
        let durationMs: Int64
        let startedAtMs: Int64
        let sampleCount: Int64
        let byteCount: Int64
        let sha256: String
        let relativeName: String
        let bookmarksMs: [Int64]
        let interrupted: Bool
    }

    private let queue = DispatchQueue(label: "LingoTrailWatch.AudioPipeline")
    private let directory: URL
    private let inputFormat: AVAudioFormat
    private let pcm16kFormat: AVAudioFormat
    private let converter: AVAudioConverter
    private let sessionId: String
    private let maxSegmentDurationMs: Int64
    private let onSealed: @Sendable (Result<SealedOutput, Error>) -> Void

    private var currentFile: AVAudioFile?
    private var currentSegmentId: String = ""
    private var currentPartialURL: URL?
    private var currentSidecarURL: URL?
    private var currentSegmentStartedAtMs: Int64 = 0
    private var segmentIndex: Int = 0
    private var sessionAccumulatedMs: Int64 = 0
    private var currentSegmentOutputFrames: Int64 = 0
    private var bookmarks: [Int64] = []
    private var closed = false

    init(
        directory: URL,
        sessionId: String,
        initialOffsetMs: Int64,
        initialIndex: Int,
        inputFormat: AVAudioFormat,
        maxSegmentDurationMs: Int64 = defaultSegmentDurationMs,
        onSealed: @escaping @Sendable (Result<SealedOutput, Error>) -> Void
    ) throws {
        guard let targetPCM = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.targetSampleRate,
            channels: 1,
            interleaved: false
        ), let conv = AVAudioConverter(from: inputFormat, to: targetPCM) else {
            throw NSError(domain: "LingoTrailWatch", code: 1005, userInfo: [
                NSLocalizedDescriptionKey: "无法创建麦克风输入到 16kHz 单声道的音频转换器。"
            ])
        }
        self.directory = directory
        self.sessionId = sessionId
        self.sessionAccumulatedMs = initialOffsetMs
        self.segmentIndex = initialIndex
        self.inputFormat = inputFormat
        self.pcm16kFormat = targetPCM
        self.converter = conv
        self.maxSegmentDurationMs = max(1_000, maxSegmentDurationMs)
        self.onSealed = onSealed
        try openNewSegmentFile()
    }

    func recordBookmark() -> Int64 {
        queue.sync {
            let currentSegMs = Int64(((Double(currentSegmentOutputFrames) / Self.targetSampleRate) * 1000.0).rounded())
            let totalMs = sessionAccumulatedMs + currentSegMs
            bookmarks.append(totalMs)
            persistCurrentSidecar()
            return totalMs
        }
    }

    func currentElapsedMs() -> Int64 {
        queue.sync {
            let currentSegMs = Int64(((Double(currentSegmentOutputFrames) / Self.targetSampleRate) * 1000.0).rounded())
            return sessionAccumulatedMs + currentSegMs
        }
    }

    func append(buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return }
        copy.frameLength = buffer.frameLength
        let srcList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
        let dstList = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for i in 0..<min(srcList.count, dstList.count) {
            if let s = srcList[i].mData, let d = dstList[i].mData {
                memcpy(d, s, Int(min(srcList[i].mDataByteSize, dstList[i].mDataByteSize)))
            }
        }

        queue.async { [weak self] in
            self?.writeCopiedBuffer(copy)
        }
    }

    func finishAndSeal(interrupted: Bool) -> (nextOffsetMs: Int64, nextIndex: Int) {
        queue.sync {
            closed = true
            sealActiveSegment(interrupted: interrupted)
            return (sessionAccumulatedMs, segmentIndex)
        }
    }

    private func writeCopiedBuffer(_ pcm: AVAudioPCMBuffer) {
        guard !closed, let audioFile = currentFile else { return }
        let ratio = Self.targetSampleRate / max(inputFormat.sampleRate, 1.0)
        let outCapacity = AVAudioFrameCount((Double(pcm.frameLength) * ratio).rounded(.up)) + 64
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: pcm16kFormat, frameCapacity: outCapacity) else { return }

        var providedInput = false
        var convError: NSError?
        let status = converter.convert(to: outBuffer, error: &convError) { _, outStatus in
            if !providedInput {
                providedInput = true
                outStatus.pointee = .haveData
                return pcm
            }
            outStatus.pointee = .noDataNow
            return nil
        }

        if status == .error || convError != nil {
            sealActiveSegment(interrupted: true)
            closed = true
            onSealed(.failure(convError ?? NSError(domain: "LingoTrailWatch", code: 1006, userInfo: [
                NSLocalizedDescriptionKey: "16kHz 音频转换失败，已保护性封存当前片段。"
            ])))
            return
        }

        guard outBuffer.frameLength > 0 else { return }

        do {
            try audioFile.write(from: outBuffer)
        } catch {
            sealActiveSegment(interrupted: true)
            closed = true
            onSealed(.failure(NSError(domain: "LingoTrailWatch", code: 1007, userInfo: [
                NSLocalizedDescriptionKey: "录音写入失败（\(error.localizedDescription)），已保护性封存当前片段。"
            ])))
            return
        }

        currentSegmentOutputFrames += Int64(outBuffer.frameLength)
        let segDurationMs = Int64(((Double(currentSegmentOutputFrames) / Self.targetSampleRate) * 1000.0).rounded())

        var approxSize: Int64 = 0
        if (currentSegmentOutputFrames % Self.fileSizeCheckIntervalFrames) < Int64(outBuffer.frameLength),
           let url = currentPartialURL {
            approxSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        }

        if segDurationMs >= maxSegmentDurationMs || approxSize >= Self.rotateSizeThresholdBytes {
            // Seamless 5-minute rotation reusing the active microphone capture stream and converter!
            sealActiveSegment(interrupted: false)
            do {
                try openNewSegmentFile()
            } catch {
                closed = true
                onSealed(.failure(error))
            }
        }
    }

    private func persistCurrentSidecar() {
        guard let sidecarURL = currentSidecarURL, !currentSegmentId.isEmpty else { return }
        let sidecar = PartialSegmentSidecar(
            segmentId: currentSegmentId,
            sessionId: sessionId,
            index: segmentIndex,
            startMs: sessionAccumulatedMs,
            startedAtMs: currentSegmentStartedAtMs,
            bookmarksMs: bookmarks
        )
        if let data = try? JSONEncoder().encode(sidecar) {
            try? data.write(to: sidecarURL, options: .atomic)
        }
    }

    private func openNewSegmentFile() throws {
        let segID = UUID().uuidString.lowercased()
        let partialURL = directory.appending(path: "\(segID).partial.m4a")
        let sidecarURL = directory.appending(path: "\(segID).partial.meta.json")
        let startedAtMs = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: Self.targetSampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: Self.targetBitRate,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue
        ]
        do {
            let file = try AVAudioFile(
                forWriting: partialURL,
                settings: settings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
            self.currentFile = file
            self.currentSegmentId = segID
            self.currentPartialURL = partialURL
            self.currentSidecarURL = sidecarURL
            self.currentSegmentStartedAtMs = startedAtMs
            self.currentSegmentOutputFrames = 0
            persistCurrentSidecar()
        } catch {
            try? FileManager.default.removeItem(at: partialURL)
            try? FileManager.default.removeItem(at: sidecarURL)
            throw NSError(domain: "LingoTrailWatch", code: 1008, userInfo: [
                NSLocalizedDescriptionKey: "无法创建 16kHz 单声道 32kbps AAC 录音文件（\(error.localizedDescription)）。"
            ])
        }
    }

    private func sealActiveSegment(interrupted: Bool) {
        guard let audioFile = currentFile, let partialURL = currentPartialURL else { return }
        let sidecarURL = currentSidecarURL
        let segStartedAtMs = currentSegmentStartedAtMs > 0
            ? currentSegmentStartedAtMs
            : Int64((Date().timeIntervalSince1970 * 1000).rounded())
        audioFile.close()
        currentFile = nil
        currentPartialURL = nil
        currentSidecarURL = nil
        if let sidecarURL {
            try? FileManager.default.removeItem(at: sidecarURL)
        }

        guard currentSegmentOutputFrames > 0 else {
            try? FileManager.default.removeItem(at: partialURL)
            return
        }

        let segDurationMs = max(1, Int64(((Double(currentSegmentOutputFrames) / Self.targetSampleRate) * 1000.0).rounded()))
        let startMs = sessionAccumulatedMs
        let endMs = startMs + segDurationMs
        let segBookmarks = bookmarks.filter { $0 >= (startMs - 15_000) && $0 <= (endMs + 15_000) }
        let m4aName = "\(currentSegmentId).m4a"
        let finalURL = directory.appending(path: m4aName)

        do {
            try? FileManager.default.removeItem(at: finalURL)
            try FileManager.default.moveItem(at: partialURL, to: finalURL)
            let (sha, bytes) = try watchSHA256File(finalURL)
            let output = SealedOutput(
                segmentId: currentSegmentId,
                sessionId: sessionId,
                index: segmentIndex,
                startMs: startMs,
                endMs: endMs,
                durationMs: segDurationMs,
                startedAtMs: segStartedAtMs,
                sampleCount: max(1, currentSegmentOutputFrames),
                byteCount: bytes,
                sha256: sha,
                relativeName: m4aName,
                bookmarksMs: segBookmarks,
                interrupted: interrupted
            )
            sessionAccumulatedMs = endMs
            segmentIndex += 1
            onSealed(.success(output))
        } catch {
            onSealed(.failure(error))
        }
    }
}

@Observable
final class WatchRecorderController {
    static let initialAutoBlackoutDelay: TimeInterval = 3.0
    static let wakeControlsDuration: TimeInterval = 4.5

    private(set) var phase: WatchRecorderPhase = .idle
    private(set) var elapsedMs: Int64 = 0
    private(set) var bookmarkCount: Int = 0
    private(set) var pendingCount: Int = 0
    private(set) var corruptedSegments: [WatchSegmentRecord] = []
    private(set) var isBlackoutStealth: Bool = false
    private(set) var isLuminanceReduced: Bool = false
    var statusMessage: String?

    var isActivelyRecording: Bool {
        if case .recording = phase { return true }
        return false
    }

    var isRecordingStealthActive: Bool {
        isActivelyRecording && isBlackoutStealth
    }

    private var store: WatchSegmentStore?
    private var transfer: WatchTransferCoordinator?
    private var engine: AVAudioEngine?
    private var pipeline: SegmentAudioPipeline?
    private var timer: Timer?
    private var autoBlackoutTask: Task<Void, Never>?
    private var sessionOffsetMs: Int64 = 0
    private var nextSegmentIndex: Int = 0
    private var isRequestingPermission = false
    private var interruptionObserver: NSObjectProtocol?
    private var mediaResetObserver: NSObjectProtocol?
    private var engineConfigObserver: NSObjectProtocol?
    #if targetEnvironment(simulator)
    private var simulatorFeedTimer: Timer?
    private var simulatorWAVFile: AVAudioFile?
    private static weak var activeSimController: WatchRecorderController?
    #endif

    init() {
        do {
            let segmentStore = try WatchSegmentStore()
            self.store = segmentStore
            self.transfer = WatchTransferCoordinator(
                onReceipts: { [weak self] ids in
                    guard let self, let store = self.store else { return }
                    store.applyPhoneReceipts(ids)
                    self.refreshCounts()
                },
                onMissingOnPhone: { [weak self] missingIDs in
                    guard let self, let store = self.store else { return }
                    store.requeueMissingOnPhone(missingIDs)
                    self.flushTransfers()
                },
                onTransferDone: { [weak self] fileID, err in
                    guard let self, let store = self.store else { return }
                    store.markSystemTransferFinished(id: fileID, error: err)
                    self.refreshCounts()
                    if !self.isActivelyRecording {
                        self.transfer?.syncAwaitingReceipts(store.awaitingReceiptSegmentIDs)
                    }
                },
                onReadyToSync: { [weak self] in
                    self?.flushTransfers()
                }
            )
            refreshCounts()
            flushTransfers()
        } catch {
            self.statusMessage = error.localizedDescription
        }

        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            Task { @MainActor [weak self] in
                self?.handleAudioInterruption(rawType: rawType)
            }
        }

        mediaResetObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleAudioInterruption(rawType: 1)
            }
        }

        engineConfigObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let changedEngineID = (note.object as? AVAudioEngine).map(ObjectIdentifier.init)
            Task { @MainActor [weak self] in
                guard let self,
                      let activeEngine = self.engine,
                      changedEngineID == nil || changedEngineID == ObjectIdentifier(activeEngine),
                      !activeEngine.isRunning else { return }
                self.handleAudioInterruption(rawType: 1)
            }
        }

        #if targetEnvironment(simulator)
        Self.activeSimController = self
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            nil,
            { _, _, _, _, _ in
                Task { @MainActor in
                    WatchRecorderController.activeSimController?.simulateIncomingCallInterruption()
                }
            },
            "com.lingotrail.watch.sim.interrupt" as CFString,
            nil,
            .deliverImmediately
        )
        #endif
    }

    deinit {
        autoBlackoutTask?.cancel()
        if let obs = interruptionObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let obs = mediaResetObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let obs = engineConfigObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    func updateLuminanceReduced(_ reduced: Bool) {
        guard isLuminanceReduced != reduced else { return }
        isLuminanceReduced = reduced
        if reduced && isActivelyRecording {
            isBlackoutStealth = true
            autoBlackoutTask?.cancel()
            autoBlackoutTask = nil
        } else if !reduced && isActivelyRecording && !isBlackoutStealth {
            refreshElapsedOnce()
        }
        updateDisplayTimerState()
    }

    func enterStealthNow() {
        guard isActivelyRecording else { return }
        autoBlackoutTask?.cancel()
        autoBlackoutTask = nil
        isBlackoutStealth = true
        updateDisplayTimerState()
    }

    func wakeControlsTemporarily() {
        guard isActivelyRecording else { return }
        isBlackoutStealth = false
        refreshElapsedOnce()
        updateDisplayTimerState()
        scheduleAutoBlackout(after: Self.wakeControlsDuration)
    }

    private func scheduleAutoBlackout(after delay: TimeInterval) {
        autoBlackoutTask?.cancel()
        guard isActivelyRecording else { return }
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["LINGOTRAIL_WATCH_DISABLE_AUTO_BLACKOUT"] == "1" {
            return
        }
        #endif
        autoBlackoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int((delay * 1000).rounded())))
            guard !Task.isCancelled, let self, self.isActivelyRecording else { return }
            self.isBlackoutStealth = true
            self.updateDisplayTimerState()
        }
    }

    private func playWatchHaptic(_ kind: WKHapticType) {
        #if canImport(WatchKit) && !targetEnvironment(simulator)
        WKInterfaceDevice.current().play(kind)
        #endif
    }

    func startNewSession() {
        guard !isRequestingPermission else { return }
        statusMessage = nil
        let newSessionID = UUID().uuidString.lowercased()
        sessionOffsetMs = 0
        nextSegmentIndex = 0
        bookmarkCount = 0
        elapsedMs = 0
        requestPermissionAndCapture(sessionId: newSessionID)
    }

    func pause() {
        guard case .recording(let sessionId) = phase else { return }
        tearDownActiveEngine(interrupted: false)
        phase = .paused(sessionId: sessionId)
        flushTransfers(allowInteractiveRadio: true)
    }

    func resume() {
        guard !isRequestingPermission else { return }
        let sessionId: String
        switch phase {
        case .paused(let sid), .interrupted(let sid, _):
            sessionId = sid
        default:
            return
        }
        statusMessage = nil
        requestPermissionAndCapture(sessionId: sessionId)
    }

    private func requestPermissionAndCapture(sessionId: String) {
        #if targetEnvironment(simulator)
        if let simWAVPath = ProcessInfo.processInfo.environment["LINGOTRAIL_WATCH_SIM_WAV_PATH"],
           !simWAVPath.isEmpty {
            beginEngineCapture(sessionId: sessionId)
            return
        }
        #endif
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            beginEngineCapture(sessionId: sessionId)
        case .denied:
            statusMessage = "请在手表设置中允许 LingoTrail 使用麦克风。"
        case .undetermined:
            isRequestingPermission = true
            Task { @MainActor [weak self] in
                let granted = await AVAudioApplication.requestRecordPermission()
                guard let self else { return }
                self.isRequestingPermission = false
                if granted {
                    self.beginEngineCapture(sessionId: sessionId)
                } else {
                    self.statusMessage = "请在手表设置中允许 LingoTrail 使用麦克风。"
                }
            }
        @unknown default:
            beginEngineCapture(sessionId: sessionId)
        }
    }

    func stopSession() {
        switch phase {
        case .recording:
            tearDownActiveEngine(interrupted: false)
        case .paused, .interrupted:
            break
        case .idle:
            return
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        phase = .idle
        isBlackoutStealth = false
        sessionOffsetMs = 0
        nextSegmentIndex = 0
        elapsedMs = 0
        bookmarkCount = 0
        playWatchHaptic(.stop)
        flushTransfers(allowInteractiveRadio: true)
    }

    func addBookmark(keepStealth: Bool = false) {
        guard case .recording = phase, let pipeline else { return }
        let atMs = pipeline.recordBookmark()
        bookmarkCount += 1
        playWatchHaptic(.click)
        if !keepStealth {
            statusMessage = String(format: "已打点 %.1f 秒", Double(atMs) / 1000.0)
            if !isBlackoutStealth {
                scheduleAutoBlackout(after: Self.wakeControlsDuration)
            }
        }
    }

    func manualSync() {
        flushTransfers(allowInteractiveRadio: true)
    }

    func discardCorrupted(_ id: String) {
        store?.discardCorruptedSegment(id: id)
        refreshCounts()
    }

    #if targetEnvironment(simulator)
    func simulateIncomingCallInterruption() {
        handleAudioInterruption(rawType: 1)
    }
    #endif

    private func handleAudioInterruption(rawType: UInt?) {
        // AVAudioSession.InterruptionType.began has rawValue == 1
        guard rawType == 1 else { return }
        // Never pretend to keep recording after an incoming call or system interruption!
        if case .recording(let sessionId) = phase {
            tearDownActiveEngine(interrupted: true)
            phase = .interrupted(sessionId: sessionId, reason: "来电或音频打断，当前片段已封存。点“继续”恢复录音。")
            statusMessage = "录音被打断，已完成片段已安全保存。"
            flushTransfers(allowInteractiveRadio: true)
        }
    }

    private func beginEngineCapture(sessionId: String) {
        guard let store else {
            statusMessage = "录音存储未就绪。"
            return
        }
        do {
            try store.ensureCapacityForRecording()
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.record, mode: .default)
            try audioSession.setActive(true)

            var segLimitMs: Int64 = SegmentAudioPipeline.defaultSegmentDurationMs
            #if targetEnvironment(simulator)
            if let overrideMs = ProcessInfo.processInfo.environment["LINGOTRAIL_WATCH_SIM_SEGMENT_MS"].flatMap(Int64.init),
               overrideMs >= 1_000 {
                segLimitMs = overrideMs
            }
            if let simWAVPath = ProcessInfo.processInfo.environment["LINGOTRAIL_WATCH_SIM_WAV_PATH"],
               !simWAVPath.isEmpty {
                let wavFile = try AVAudioFile(forReading: URL(fileURLWithPath: simWAVPath))
                let pipe = try SegmentAudioPipeline(
                    directory: store.directory,
                    sessionId: sessionId,
                    initialOffsetMs: sessionOffsetMs,
                    initialIndex: nextSegmentIndex,
                    inputFormat: wavFile.processingFormat,
                    maxSegmentDurationMs: segLimitMs
                ) { [weak self] result in
                    Task { @MainActor [weak self] in
                        self?.handleSealedSegmentResult(result)
                    }
                }
                self.simulatorWAVFile = wavFile
                self.pipeline = pipe
                self.phase = .recording(sessionId: sessionId)
                self.isBlackoutStealth = false
                startSimulatorWAVFeeder(pipe: pipe)
                playWatchHaptic(.start)
                updateDisplayTimerState()
                scheduleAutoBlackout(after: Self.initialAutoBlackoutDelay)
                return
            }
            #endif

            let audioEngine = AVAudioEngine()
            let inputNode = audioEngine.inputNode
            let hwFormat = inputNode.outputFormat(forBus: 0)
            guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
                throw NSError(domain: "LingoTrailWatch", code: 1004, userInfo: [
                    NSLocalizedDescriptionKey: "麦克风输入不可用，请检查手表麦克风权限。"
                ])
            }

            let pipe = try SegmentAudioPipeline(
                directory: store.directory,
                sessionId: sessionId,
                initialOffsetMs: sessionOffsetMs,
                initialIndex: nextSegmentIndex,
                inputFormat: hwFormat,
                maxSegmentDurationMs: segLimitMs
            ) { [weak self] result in
                Task { @MainActor [weak self] in
                    self?.handleSealedSegmentResult(result)
                }
            }

            inputNode.installTap(onBus: 0, bufferSize: SegmentAudioPipeline.tapBufferFrames, format: hwFormat) { buffer, _ in
                pipe.append(buffer: buffer)
            }
            audioEngine.prepare()
            try audioEngine.start()

            self.engine = audioEngine
            self.pipeline = pipe
            self.phase = .recording(sessionId: sessionId)
            self.isBlackoutStealth = false
            playWatchHaptic(.start)
            updateDisplayTimerState()
            scheduleAutoBlackout(after: Self.initialAutoBlackoutDelay)
        } catch {
            isBlackoutStealth = false
            phase = nextSegmentIndex > 0
                ? .interrupted(sessionId: sessionId, reason: error.localizedDescription)
                : .idle
            statusMessage = error.localizedDescription
        }
    }

    #if targetEnvironment(simulator)
    private func startSimulatorWAVFeeder(pipe: SegmentAudioPipeline) {
        simulatorFeedTimer?.invalidate()
        simulatorFeedTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let wav = self.simulatorWAVFile else { return }
                let fmt = wav.processingFormat
                let chunkFrames = AVAudioFrameCount(max(1.0, fmt.sampleRate * 0.1))
                guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunkFrames) else { return }
                if wav.framePosition >= wav.length {
                    wav.framePosition = 0
                }
                do {
                    try wav.read(into: buf, frameCount: chunkFrames)
                    if buf.frameLength > 0 {
                        pipe.append(buffer: buf)
                    }
                } catch {
                    wav.framePosition = 0
                }
            }
        }
    }
    #endif

    private func tearDownActiveEngine(interrupted: Bool) {
        autoBlackoutTask?.cancel()
        autoBlackoutTask = nil
        isBlackoutStealth = false
        timer?.invalidate()
        timer = nil
        #if targetEnvironment(simulator)
        simulatorFeedTimer?.invalidate()
        simulatorFeedTimer = nil
        simulatorWAVFile = nil
        #endif
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        if let pipeline {
            let next = pipeline.finishAndSeal(interrupted: interrupted)
            sessionOffsetMs = next.nextOffsetMs
            nextSegmentIndex = next.nextIndex
            elapsedMs = sessionOffsetMs
        }
        pipeline = nil
    }

    private func handleSealedSegmentResult(_ result: Result<SegmentAudioPipeline.SealedOutput, Error>) {
        guard let store else { return }
        switch result {
        case .success(let out):
            let rec = WatchSegmentRecord(
                id: out.segmentId,
                sessionId: out.sessionId,
                index: out.index,
                startMs: out.startMs,
                endMs: out.endMs,
                durationMs: out.durationMs,
                sampleCount: out.sampleCount,
                byteCount: out.byteCount,
                sha256: out.sha256,
                relativePath: out.relativeName,
                bookmarksMs: out.bookmarksMs,
                state: out.interrupted ? .interrupted : .sealed,
                transferFinished: false,
                phoneReceiptConfirmed: false,
                createdAtMs: out.startedAtMs,
                lastError: nil
            )
            do {
                try store.addSealedSegment(rec)
                refreshCounts()
                flushTransfers()
                if case .recording = phase {
                    try store.ensureCapacityForRecording()
                }
            } catch {
                if case .recording(let sid) = phase {
                    tearDownActiveEngine(interrupted: true)
                    phase = .interrupted(sessionId: sid, reason: error.localizedDescription)
                }
                statusMessage = error.localizedDescription
            }

        case .failure(let err):
            if case .recording(let sid) = phase {
                tearDownActiveEngine(interrupted: true)
                phase = .interrupted(sessionId: sid, reason: err.localizedDescription)
            }
            statusMessage = err.localizedDescription
        }
    }

    private func refreshElapsedOnce() {
        guard let pipe = pipeline else { return }
        elapsedMs = pipe.currentElapsedMs()
    }

    private func updateDisplayTimerState() {
        let shouldTick = isActivelyRecording && !isBlackoutStealth && !isLuminanceReduced
        guard shouldTick else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        refreshElapsedOnce()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isActivelyRecording, !self.isBlackoutStealth, !self.isLuminanceReduced else {
                    self?.timer?.invalidate()
                    self?.timer = nil
                    return
                }
                self.refreshElapsedOnce()
            }
        }
    }

    private func flushTransfers(allowInteractiveRadio: Bool? = nil) {
        guard let store else { return }
        transfer?.enqueuePending(store.pendingDeliverySegments, store: store)
        let shouldPingReceipts = allowInteractiveRadio ?? !isActivelyRecording
        if shouldPingReceipts {
            transfer?.syncAwaitingReceipts(store.awaitingReceiptSegmentIDs)
        }
        refreshCounts()
    }

    private func refreshCounts() {
        guard let store else { return }
        pendingCount = store.pendingDeliverySegments.count
        corruptedSegments = store.corruptedSegments
    }
}
