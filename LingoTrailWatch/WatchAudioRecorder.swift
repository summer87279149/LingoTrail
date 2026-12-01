@preconcurrency import AVFoundation
import Foundation
import Observation
import os
#if canImport(WatchKit)
import WatchKit
#endif

/// Installed strictly from a non-isolated background queue so the tap closure never inherits `@MainActor`
/// isolation and never triggers `_swift_task_checkIsolatedSwift` on CoreAudio's `AURemoteIO::IOThread`.
nonisolated private func installRealtimeAudioTap(
    on inputNode: AVAudioInputNode,
    bufferSize: AVAudioFrameCount,
    format: AVAudioFormat,
    pipeline: SegmentAudioPipeline
) {
    inputNode.installTap(onBus: 0, bufferSize: bufferSize, format: format) { buffer, _ in
        pipeline.appendRealtimeBuffer(buffer)
    }
}

/// Serial background writer that captures microphone PCM into crash-recoverable 16 kHz mono 16-bit `.partial.caf`
/// with 1-second write coalescing and zero realtime-thread heap allocations, then encodes sealed segments to
/// 24 kbps AAC `.m4a` on a background utility queue without dropping tap samples across 5-minute rotations.
nonisolated private final class SegmentAudioPipeline: @unchecked Sendable {
    static let targetSampleRate: Double = 16_000.0
    static let targetBitRate: Int = 24_000
    static let tapBufferFrames: AVAudioFrameCount = 16_384
    static let poolBufferCount: Int = 8
    static let stagingFlushFrames: AVAudioFrameCount = 16_000 // 1.0s coalesced disk write (32 KB Int16)
    static let defaultSegmentDurationMs: Int64 = 300_000
    static let rotateSizeThresholdBytes: Int64 = 14 * 1024 * 1024

    private static let sealQueue = DispatchQueue(label: "LingoTrailWatch.AudioSeal", qos: .utility)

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

    struct ProgressSnapshot: Sendable {
        let elapsedMs: Int64
        let skippedSilenceMs: Int64
        let isSilenceDormant: Bool
    }

    private let queue = DispatchQueue(label: "LingoTrailWatch.AudioPipeline", qos: .userInitiated)
    private let directory: URL
    private let inputFormat: AVAudioFormat
    private let pcm16kFormat: AVAudioFormat
    private let converter: AVAudioConverter
    private let poolBufferCapacity: AVAudioFrameCount
    private let bufferPoolLock: OSAllocatedUnfairLock<[AVAudioPCMBuffer]>
    private let progressLock: OSAllocatedUnfairLock<ProgressSnapshot>
    private let conversionOutputBuffer: AVAudioPCMBuffer
    private let stagingBuffer: AVAudioPCMBuffer
    private let silenceGate: SmartSilenceGate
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
    private var sessionSkippedSilenceMs: Int64 = 0
    private var currentSegmentOutputFrames: Int64 = 0
    private var bookmarks: [Int64] = []
    private var closed = false

    init(
        directory: URL,
        sessionId: String,
        initialOffsetMs: Int64,
        initialIndex: Int,
        initialSkippedSilenceMs: Int64,
        skipSilenceEnabled: Bool,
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

        let poolCap = max(Self.tapBufferFrames, 16_384)
        var initialPool: [AVAudioPCMBuffer] = []
        initialPool.reserveCapacity(Self.poolBufferCount)
        for _ in 0..<Self.poolBufferCount {
            if let buf = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: poolCap) {
                initialPool.append(buf)
            }
        }

        let ratio = Self.targetSampleRate / max(inputFormat.sampleRate, 1.0)
        let convOutCap = max(AVAudioFrameCount((Double(poolCap) * ratio).rounded(.up)) + 128, 4_096)
        guard let convOutBuf = AVAudioPCMBuffer(pcmFormat: targetPCM, frameCapacity: convOutCap),
              let stageBuf = AVAudioPCMBuffer(pcmFormat: targetPCM, frameCapacity: Self.stagingFlushFrames) else {
            throw NSError(domain: "LingoTrailWatch", code: 1009, userInfo: [
                NSLocalizedDescriptionKey: "无法分配音频缓存池。"
            ])
        }
        stageBuf.frameLength = 0

        let gate = SmartSilenceGate(isEnabled: skipSilenceEnabled, sampleRate: Self.targetSampleRate)

        self.directory = directory
        self.sessionId = sessionId
        self.sessionAccumulatedMs = initialOffsetMs
        self.segmentIndex = initialIndex
        self.sessionSkippedSilenceMs = initialSkippedSilenceMs
        self.inputFormat = inputFormat
        self.pcm16kFormat = targetPCM
        self.converter = conv
        self.silenceGate = gate
        self.poolBufferCapacity = poolCap
        self.bufferPoolLock = OSAllocatedUnfairLock(initialState: initialPool)
        self.progressLock = OSAllocatedUnfairLock(initialState: ProgressSnapshot(
            elapsedMs: initialOffsetMs,
            skippedSilenceMs: initialSkippedSilenceMs,
            isSilenceDormant: gate.isDormant
        ))
        self.conversionOutputBuffer = convOutBuf
        self.stagingBuffer = stageBuf
        self.maxSegmentDurationMs = max(1_000, maxSegmentDurationMs)
        self.onSealed = onSealed
        if !skipSilenceEnabled {
            try ensureSegmentFileOpened()
        }
    }

    func currentProgress() -> ProgressSnapshot {
        progressLock.withLock { $0 }
    }

    func setSkipSilenceEnabled(_ enabled: Bool) {
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            do {
                try self.silenceGate.setEnabled(enabled) { preRoll in
                    try self.appendWrittenSamples(preRoll)
                }
                if !enabled {
                    try self.ensureSegmentFileOpened()
                }
                self.updateProgressSnapshot()
            } catch {
                self.sealActiveSegment(interrupted: true)
                self.closed = true
                self.onSealed(.failure(error))
            }
        }
    }

    func recordBookmark() -> Int64 {
        queue.sync {
            guard !closed else { return currentProgress().elapsedMs }
            // Wake from silence sleep and rescue the last 1.5s pre-roll so the marked moment is saved!
            try? silenceGate.forceWake { preRoll in
                try self.appendWrittenSamples(preRoll)
            }
            let currentSegMs = Int64(((Double(currentSegmentOutputFrames) / Self.targetSampleRate) * 1000.0).rounded())
            let totalMs = sessionAccumulatedMs + currentSegMs
            bookmarks.append(totalMs)
            persistCurrentSidecar()
            updateProgressSnapshot()
            return totalMs
        }
    }

    func appendRealtimeBuffer(_ buffer: AVAudioPCMBuffer) {
        let frames = buffer.frameLength
        guard frames > 0 else { return }

        var fromPool = false
        let copy: AVAudioPCMBuffer
        if frames <= poolBufferCapacity,
           let pooled = bufferPoolLock.withLock({ pool -> AVAudioPCMBuffer? in
               pool.isEmpty ? nil : pool.removeLast()
           }) {
            copy = pooled
            fromPool = true
        } else {
            guard let fallback = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: frames) else { return }
            copy = fallback
        }

        copy.frameLength = frames
        let srcList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
        let dstList = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for i in 0..<min(srcList.count, dstList.count) {
            if let s = srcList[i].mData, let d = dstList[i].mData {
                memcpy(d, s, Int(min(srcList[i].mDataByteSize, dstList[i].mDataByteSize)))
            }
        }

        queue.async { [weak self] in
            self?.writeCopiedBuffer(copy, returnToPool: fromPool)
        }
    }

    func finishAndSeal(interrupted: Bool) -> (nextOffsetMs: Int64, nextIndex: Int, nextSkippedMs: Int64) {
        queue.sync {
            closed = true
            silenceGate.discardPendingPreRollAtStop()
            sealActiveSegment(interrupted: interrupted)
            let totalSkipped = sessionSkippedSilenceMs + silenceGate.skippedSilenceMs
            return (sessionAccumulatedMs, segmentIndex, totalSkipped)
        }
    }

    private func recycleBuffer(_ buffer: AVAudioPCMBuffer) {
        bufferPoolLock.withLock { pool in
            if pool.count < Self.poolBufferCount {
                pool.append(buffer)
            }
        }
    }

    private func writeCopiedBuffer(_ pcm: AVAudioPCMBuffer, returnToPool: Bool) {
        defer {
            if returnToPool {
                recycleBuffer(pcm)
            }
        }
        guard !closed else { return }

        var remainingOffset: AVAudioFrameCount = 0
        let totalInputFrames = pcm.frameLength
        let ratio = Self.targetSampleRate / max(inputFormat.sampleRate, 1.0)

        // Handle arbitrarily large simulator WAV buffers or standard hardware slices without reallocating.
        if AVAudioFrameCount((Double(totalInputFrames) * ratio).rounded(.up)) + 64 <= conversionOutputBuffer.frameCapacity {
            if !convertAndStage(pcm) {
                return
            }
        } else {
            // Rare oversized slice fallback (e.g. test injection)
            let stepCapacity = max(AVAudioFrameCount(1_024), poolBufferCapacity)
            guard let sliceBuf = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: stepCapacity) else { return }
            while remainingOffset < totalInputFrames {
                let count = min(stepCapacity, totalInputFrames - remainingOffset)
                sliceBuf.frameLength = count
                let bytesPerSample = Int(inputFormat.streamDescription.pointee.mBytesPerFrame)
                let srcList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: pcm.audioBufferList))
                let dstList = UnsafeMutableAudioBufferListPointer(sliceBuf.mutableAudioBufferList)
                for ch in 0..<min(srcList.count, dstList.count) {
                    if let s = srcList[ch].mData, let d = dstList[ch].mData {
                        memcpy(d, s.advanced(by: Int(remainingOffset) * bytesPerSample), Int(count) * bytesPerSample)
                    }
                }
                if !convertAndStage(sliceBuf) {
                    return
                }
                remainingOffset += count
            }
        }

        let segDurationMs = Int64(((Double(currentSegmentOutputFrames) / Self.targetSampleRate) * 1000.0).rounded())
        let approxPCMBytes = currentSegmentOutputFrames * 2
        if segDurationMs >= maxSegmentDurationMs || approxPCMBytes >= Self.rotateSizeThresholdBytes {
            sealActiveSegment(interrupted: false)
            if !silenceGate.isEnabled {
                do {
                    try ensureSegmentFileOpened()
                } catch {
                    closed = true
                    onSealed(.failure(error))
                }
            }
        }
    }

    private func updateProgressSnapshot() {
        let currentSegMs = Int64(((Double(currentSegmentOutputFrames) / Self.targetSampleRate) * 1000.0).rounded())
        let snapshot = ProgressSnapshot(
            elapsedMs: sessionAccumulatedMs + currentSegMs,
            skippedSilenceMs: sessionSkippedSilenceMs + silenceGate.skippedSilenceMs,
            isSilenceDormant: silenceGate.isDormant
        )
        progressLock.withLock { $0 = snapshot }
    }

    private func convertAndStage(_ inputChunk: AVAudioPCMBuffer) -> Bool {
        conversionOutputBuffer.frameLength = 0
        var providedInput = false
        var convError: NSError?
        let status = converter.convert(to: conversionOutputBuffer, error: &convError) { _, outStatus in
            if !providedInput {
                providedInput = true
                outStatus.pointee = .haveData
                return inputChunk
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
            return false
        }

        let outFrames = conversionOutputBuffer.frameLength
        guard outFrames > 0,
              let srcPtr = conversionOutputBuffer.floatChannelData?[0] else {
            return true
        }

        do {
            try silenceGate.process(
                samples: srcPtr,
                count: Int(outFrames),
                emitPreRoll: { preRoll in
                    try self.appendWrittenSamples(preRoll)
                },
                emitLive: { live in
                    try self.appendWrittenSamples(live)
                },
                onSleep: {
                    // Flush trailing hangover audio cleanly before entering dormant flash-idle state.
                    try self.flushStagingBuffer()
                }
            )
            updateProgressSnapshot()
            return true
        } catch {
            sealActiveSegment(interrupted: true)
            closed = true
            onSealed(.failure(NSError(domain: "LingoTrailWatch", code: 1007, userInfo: [
                NSLocalizedDescriptionKey: "录音写入失败（\(error.localizedDescription)），已保护性封存当前片段。"
            ])))
            return false
        }
    }

    private func appendWrittenSamples(_ span: UnsafeBufferPointer<Float>) throws {
        guard !span.isEmpty, let srcPtr = span.baseAddress else { return }
        try ensureSegmentFileOpened()
        guard let dstBase = stagingBuffer.floatChannelData?[0] else { return }

        let totalFrames = AVAudioFrameCount(span.count)
        currentSegmentOutputFrames += Int64(totalFrames)
        var srcOffset: AVAudioFrameCount = 0
        while srcOffset < totalFrames {
            let space = stagingBuffer.frameCapacity - stagingBuffer.frameLength
            let toCopy = min(space, totalFrames - srcOffset)
            memcpy(
                dstBase.advanced(by: Int(stagingBuffer.frameLength)),
                srcPtr.advanced(by: Int(srcOffset)),
                Int(toCopy) * MemoryLayout<Float>.size
            )
            stagingBuffer.frameLength += toCopy
            srcOffset += toCopy

            if stagingBuffer.frameLength >= stagingBuffer.frameCapacity {
                try flushStagingBuffer()
            }
        }
    }

    private func flushStagingBuffer() throws {
        guard stagingBuffer.frameLength > 0, let audioFile = currentFile else {
            stagingBuffer.frameLength = 0
            return
        }
        defer { stagingBuffer.frameLength = 0 }
        try audioFile.write(from: stagingBuffer)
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
            try? data.write(to: sidecarURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    private func ensureSegmentFileOpened() throws {
        if currentFile != nil { return }
        let segID = UUID().uuidString.lowercased()
        let partialURL = directory.appending(path: "\(segID).partial.caf")
        let sidecarURL = directory.appending(path: "\(segID).partial.meta.json")
        let startedAtMs = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        // Crash-safe 16 kHz mono 16-bit Linear PCM CAF: zero continuous AAC CPU overhead during capture,
        // and 100% sample-exact recovery via AVAudioFile even after sudden Watch battery exhaustion!
        let pcmSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Self.targetSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        do {
            let file = try AVAudioFile(
                forWriting: partialURL,
                settings: pcmSettings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: partialURL.path
            )
            self.currentFile = file
            self.currentSegmentId = segID
            self.currentPartialURL = partialURL
            self.currentSidecarURL = sidecarURL
            self.currentSegmentStartedAtMs = startedAtMs
            self.currentSegmentOutputFrames = 0
            self.stagingBuffer.frameLength = 0
            persistCurrentSidecar()
        } catch {
            try? FileManager.default.removeItem(at: partialURL)
            try? FileManager.default.removeItem(at: sidecarURL)
            throw NSError(domain: "LingoTrailWatch", code: 1008, userInfo: [
                NSLocalizedDescriptionKey: "无法创建 16kHz 抗断电录音缓存文件（\(error.localizedDescription)）。"
            ])
        }
    }

    private func sealActiveSegment(interrupted: Bool) {
        guard let audioFile = currentFile, let partialURL = currentPartialURL else { return }
        try? flushStagingBuffer()

        let segID = currentSegmentId
        let sidecarURL = currentSidecarURL
        let segStartedAtMs = currentSegmentStartedAtMs > 0
            ? currentSegmentStartedAtMs
            : Int64((Date().timeIntervalSince1970 * 1000).rounded())
        let capturedFrames = currentSegmentOutputFrames
        let segIndex = segmentIndex
        let startMs = sessionAccumulatedMs

        audioFile.close()
        currentFile = nil
        currentPartialURL = nil
        currentSidecarURL = nil

        guard capturedFrames > 0 else {
            try? FileManager.default.removeItem(at: partialURL)
            if let sidecarURL { try? FileManager.default.removeItem(at: sidecarURL) }
            return
        }

        let segDurationMs = max(1, Int64(((Double(capturedFrames) / Self.targetSampleRate) * 1000.0).rounded()))
        let endMs = startMs + segDurationMs
        let segBookmarks = bookmarks.filter { $0 >= (startMs - 15_000) && $0 <= (endMs + 15_000) }
        sessionAccumulatedMs = endMs
        segmentIndex += 1
        currentSegmentId = ""
        currentSegmentStartedAtMs = 0
        currentSegmentOutputFrames = 0
        stagingBuffer.frameLength = 0
        updateProgressSnapshot()

        let directory = self.directory
        let sessionId = self.sessionId
        let onSealed = self.onSealed

        Self.sealQueue.async {
            ProcessInfo.processInfo.performExpiringActivity(withReason: "LingoTrailWatchSealSegment") { expired in
                if expired {
                    // Leave `.partial.caf` and `.partial.meta.json` untouched on disk so next launch recovers 100%!
                    return
                }
                let m4aName = "\(segID).m4a"
                let finalURL = directory.appending(path: m4aName)
                do {
                    let encoded = try transcodeCAFToM4A(
                        sourceURL: partialURL,
                        destinationURL: finalURL,
                        targetSampleRate: Self.targetSampleRate,
                        targetBitRate: Self.targetBitRate
                    )
                    try? FileManager.default.setAttributes(
                        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                        ofItemAtPath: finalURL.path
                    )
                    try? FileManager.default.removeItem(at: partialURL)
                    if let sidecarURL {
                        try? FileManager.default.removeItem(at: sidecarURL)
                    }
                    let (sha, bytes) = try watchSHA256File(finalURL)
                    let output = SealedOutput(
                        segmentId: segID,
                        sessionId: sessionId,
                        index: segIndex,
                        startMs: startMs,
                        endMs: startMs + encoded.durationMs,
                        durationMs: encoded.durationMs,
                        startedAtMs: segStartedAtMs,
                        sampleCount: max(1, encoded.frames),
                        byteCount: bytes,
                        sha256: sha,
                        relativeName: m4aName,
                        bookmarksMs: segBookmarks,
                        interrupted: interrupted
                    )
                    onSealed(.success(output))
                } catch {
                    onSealed(.failure(error))
                }
            }
        }
    }
}

/// Manages `AVAudioSession` and `AVAudioEngine` strictly on a dedicated serial non-isolated queue so:
/// 1) Realtime audio taps never inherit `@MainActor` isolation;
/// 2) `engine.stop()` and `AVAudioSession.setActive(false)` never stall Watch UI buttons;
/// 3) Rapid Pause/Resume/Stop actions execute in deterministic FIFO order without session races.
nonisolated private final class AudioHardwareController: @unchecked Sendable {
    private let controlQueue = DispatchQueue(label: "LingoTrailWatch.AudioControl", qos: .userInitiated)
    private var engine: AVAudioEngine?
    private var pipeline: SegmentAudioPipeline?
    private var activeGeneration: UInt64 = 0

    func startHardwareCapture(
        generation: UInt64,
        directory: URL,
        sessionId: String,
        initialOffsetMs: Int64,
        initialIndex: Int,
        initialSkippedSilenceMs: Int64,
        skipSilenceEnabled: Bool,
        maxSegmentDurationMs: Int64,
        onSealed: @escaping @Sendable (Result<SegmentAudioPipeline.SealedOutput, Error>) -> Void,
        completion: @escaping @Sendable (Result<(SegmentAudioPipeline, ObjectIdentifier), Error>) -> Void
    ) {
        controlQueue.async {
            self.tearDownCurrentLocked(interrupted: false, deactivateSession: false, notifyOthers: false)
            self.activeGeneration = generation
            do {
                let audioSession = AVAudioSession.sharedInstance()
                try audioSession.setCategory(.record, mode: .default)
                try audioSession.setActive(true)

                let audioEngine = self.engine ?? AVAudioEngine()
                let inputNode = audioEngine.inputNode
                inputNode.removeTap(onBus: 0)
                let hwFormat = inputNode.outputFormat(forBus: 0)
                guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
                    try? audioSession.setActive(false)
                    throw NSError(domain: "LingoTrailWatch", code: 1004, userInfo: [
                        NSLocalizedDescriptionKey: "麦克风输入不可用，请检查手表麦克风权限。"
                    ])
                }

                let pipe = try SegmentAudioPipeline(
                    directory: directory,
                    sessionId: sessionId,
                    initialOffsetMs: initialOffsetMs,
                    initialIndex: initialIndex,
                    initialSkippedSilenceMs: initialSkippedSilenceMs,
                    skipSilenceEnabled: skipSilenceEnabled,
                    inputFormat: hwFormat,
                    maxSegmentDurationMs: maxSegmentDurationMs,
                    onSealed: onSealed
                )

                installRealtimeAudioTap(
                    on: inputNode,
                    bufferSize: SegmentAudioPipeline.tapBufferFrames,
                    format: hwFormat,
                    pipeline: pipe
                )
                audioEngine.prepare()
                try audioEngine.start()

                self.engine = audioEngine
                self.pipeline = pipe
                completion(.success((pipe, ObjectIdentifier(audioEngine))))
            } catch {
                self.tearDownCurrentLocked(interrupted: true, deactivateSession: true, notifyOthers: false)
                completion(.failure(error))
            }
        }
    }

    func startSimulatorCapture(
        generation: UInt64,
        wavURL: URL,
        directory: URL,
        sessionId: String,
        initialOffsetMs: Int64,
        initialIndex: Int,
        initialSkippedSilenceMs: Int64,
        skipSilenceEnabled: Bool,
        maxSegmentDurationMs: Int64,
        onSealed: @escaping @Sendable (Result<SegmentAudioPipeline.SealedOutput, Error>) -> Void,
        completion: @escaping @Sendable (Result<(SegmentAudioPipeline, AVAudioFile), Error>) -> Void
    ) {
        controlQueue.async {
            self.tearDownCurrentLocked(interrupted: false, deactivateSession: false, notifyOthers: false)
            self.activeGeneration = generation
            do {
                let audioSession = AVAudioSession.sharedInstance()
                try audioSession.setCategory(.record, mode: .default)
                try audioSession.setActive(true)
                let wavFile = try AVAudioFile(forReading: wavURL)
                let pipe = try SegmentAudioPipeline(
                    directory: directory,
                    sessionId: sessionId,
                    initialOffsetMs: initialOffsetMs,
                    initialIndex: initialIndex,
                    initialSkippedSilenceMs: initialSkippedSilenceMs,
                    skipSilenceEnabled: skipSilenceEnabled,
                    inputFormat: wavFile.processingFormat,
                    maxSegmentDurationMs: maxSegmentDurationMs,
                    onSealed: onSealed
                )
                self.pipeline = pipe
                completion(.success((pipe, wavFile)))
            } catch {
                self.tearDownCurrentLocked(interrupted: true, deactivateSession: true, notifyOthers: false)
                completion(.failure(error))
            }
        }
    }

    func stopCapture(
        invalidateGeneration: UInt64,
        interrupted: Bool,
        deactivateSession: Bool,
        notifyOthers: Bool,
        completion: (@Sendable ((nextOffsetMs: Int64, nextIndex: Int, nextSkippedMs: Int64)?) -> Void)? = nil
    ) {
        controlQueue.async {
            self.activeGeneration = max(self.activeGeneration, invalidateGeneration)
            let result = self.tearDownCurrentLocked(
                interrupted: interrupted,
                deactivateSession: deactivateSession,
                notifyOthers: notifyOthers
            )
            completion?(result)
        }
    }

    @discardableResult
    private func tearDownCurrentLocked(
        interrupted: Bool,
        deactivateSession: Bool,
        notifyOthers: Bool
    ) -> (nextOffsetMs: Int64, nextIndex: Int, nextSkippedMs: Int64)? {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            if engine.isRunning {
                engine.stop()
            }
        }
        var nextState: (nextOffsetMs: Int64, nextIndex: Int, nextSkippedMs: Int64)?
        if let pipeline {
            nextState = pipeline.finishAndSeal(interrupted: interrupted)
        }
        pipeline = nil
        if deactivateSession {
            if notifyOthers {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            } else {
                try? AVAudioSession.sharedInstance().setActive(false)
            }
        }
        return nextState
    }
}

@Observable
final class WatchRecorderController {
    static let initialAutoBlackoutDelay: TimeInterval = 3.0
    static let wakeControlsDuration: TimeInterval = 4.5

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "LingoTrailWatch",
        category: "recorder"
    )
    private static let skipSilenceDefaultsKey = "LingoTrailWatch.SkipSilenceEnabled.v1"

    private(set) var phase: WatchRecorderPhase = .idle
    private(set) var elapsedMs: Int64 = 0
    private(set) var skippedSilenceMs: Int64 = 0
    private(set) var isSilenceDormant: Bool = false
    private(set) var skipSilenceEnabled: Bool = true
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
    private let hardware = AudioHardwareController()
    private var activeEngineID: ObjectIdentifier?
    private var pipeline: SegmentAudioPipeline?
    private var captureGeneration: UInt64 = 0
    private var timer: Timer?
    private var autoBlackoutTask: Task<Void, Never>?
    private var sessionOffsetMs: Int64 = 0
    private var nextSegmentIndex: Int = 0
    private(set) var isFinishing = false
    private var isRequestingPermission = false
    private var interruptionObserver: NSObjectProtocol?
    private var mediaResetObserver: NSObjectProtocol?
    private var engineConfigObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    #if targetEnvironment(simulator)
    private var simulatorFeedTimer: Timer?
    private var simulatorWAVFile: AVAudioFile?
    private static weak var activeSimController: WatchRecorderController?
    #endif

    init() {
        if UserDefaults.standard.object(forKey: Self.skipSilenceDefaultsKey) != nil {
            self.skipSilenceEnabled = UserDefaults.standard.bool(forKey: Self.skipSilenceDefaultsKey)
        } else {
            self.skipSilenceEnabled = true
        }
        #if targetEnvironment(simulator)
        if let envSkip = ProcessInfo.processInfo.environment["LINGOTRAIL_WATCH_SIM_SKIP_SILENCE"] {
            self.skipSilenceEnabled = (envSkip != "0" && envSkip.lowercased() != "false")
        }
        #endif

        do {
            let segmentStore = try WatchSegmentStore()
            self.store = segmentStore
            if let restored = segmentStore.loadSessionState() {
                self.sessionOffsetMs = restored.sessionOffsetMs
                self.nextSegmentIndex = restored.nextSegmentIndex
                self.bookmarkCount = restored.bookmarkCount
                self.elapsedMs = restored.sessionOffsetMs
                self.skippedSilenceMs = restored.skippedSilenceMs ?? 0
                if let reason = restored.interruptedReason {
                    self.phase = .interrupted(sessionId: restored.sessionId, reason: reason)
                    self.statusMessage = reason
                } else {
                    self.phase = .paused(sessionId: restored.sessionId)
                }
            }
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
                      self.isActivelyRecording,
                      let expectedID = self.activeEngineID,
                      changedEngineID == nil || changedEngineID == expectedID else { return }
                self.handleAudioRouteOrConfigChange()
            }
        }

        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            let rawReason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor [weak self] in
                guard let self, self.isActivelyRecording, let rawReason,
                      let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason),
                      reason == .oldDeviceUnavailable else { return }
                self.handleAudioRouteOrConfigChange()
            }
        }

        #if targetEnvironment(simulator)
        Self.activeSimController = self
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let simCallback: CFNotificationCallback = { _, _, name, _, _ in
            let raw = (name?.rawValue as String?) ?? ""
            Task { @MainActor in
                guard let ctrl = WatchRecorderController.activeSimController else { return }
                switch raw {
                case "com.lingotrail.watch.sim.interrupt":
                    ctrl.simulateIncomingCallInterruption()
                case "com.lingotrail.watch.sim.start":
                    ctrl.startNewSession()
                case "com.lingotrail.watch.sim.stop":
                    ctrl.stopSession()
                case "com.lingotrail.watch.sim.pause":
                    ctrl.pause()
                case "com.lingotrail.watch.sim.resume":
                    ctrl.resume()
                case "com.lingotrail.watch.sim.bookmark":
                    ctrl.addBookmark()
                case "com.lingotrail.watch.sim.toggleSkip":
                    ctrl.setSkipSilenceEnabled(!ctrl.skipSilenceEnabled)
                default:
                    break
                }
            }
        }
        for eventName in [
            "com.lingotrail.watch.sim.interrupt",
            "com.lingotrail.watch.sim.start",
            "com.lingotrail.watch.sim.stop",
            "com.lingotrail.watch.sim.pause",
            "com.lingotrail.watch.sim.resume",
            "com.lingotrail.watch.sim.bookmark",
            "com.lingotrail.watch.sim.toggleSkip"
        ] {
            CFNotificationCenterAddObserver(
                center,
                nil,
                simCallback,
                eventName as CFString,
                nil,
                .deliverImmediately
            )
        }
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
        if let obs = routeChangeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    /// Invoked when watchOS wakes the app via `.backgroundTask(.watchConnectivity)`.
    /// Waits for pending incoming WatchConnectivity events to drain before allowing watchOS to re-suspend.
    func handleBackgroundWatchConnectivityWake() async {
        for _ in 0..<25 {
            if Task.isCancelled { break }
            guard transfer?.isDeliveringIncomingContent == true else { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let store else { return }
        store.purgeAcknowledgedFiles()
        transfer?.reconcileOnly(store: store)
        flushTransfers()
    }

    func updateLuminanceReduced(_ reduced: Bool) {
        #if targetEnvironment(simulator)
        let effectiveReduced = (ProcessInfo.processInfo.environment["LINGOTRAIL_WATCH_SIM_FORCE_AWAKE"] == "1") ? false : reduced
        #else
        let effectiveReduced = reduced
        #endif
        Self.logger.debug("luminance reduced=\(effectiveReduced, privacy: .public) active=\(self.isActivelyRecording, privacy: .public)")
        guard isLuminanceReduced != effectiveReduced else { return }
        isLuminanceReduced = effectiveReduced
        if effectiveReduced && isActivelyRecording {
            isBlackoutStealth = true
            autoBlackoutTask?.cancel()
            autoBlackoutTask = nil
        } else if !effectiveReduced && isActivelyRecording {
            wakeControlsTemporarily()
        }
        updateDisplayTimerState()
    }

    func enterStealthNow() {
        guard isActivelyRecording else { return }
        autoBlackoutTask?.cancel()
        autoBlackoutTask = nil
        refreshElapsedOnce()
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
            self.refreshElapsedOnce()
            self.isBlackoutStealth = true
            self.updateDisplayTimerState()
        }
    }

    private func playWatchHaptic(_ kind: WKHapticType) {
        #if canImport(WatchKit) && !targetEnvironment(simulator)
        WKInterfaceDevice.current().play(kind)
        #endif
    }

    func setSkipSilenceEnabled(_ enabled: Bool) {
        skipSilenceEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.skipSilenceDefaultsKey)
        pipeline?.setSkipSilenceEnabled(enabled)
        if !enabled {
            isSilenceDormant = false
        }
        refreshElapsedOnce()
    }

    func openFromWatchFace() {
        switch phase {
        case .idle: startNewSession()
        case .recording: wakeControlsTemporarily()
        case .paused, .interrupted: resume()
        }
    }

    func startNewSession() {
        guard phase == .idle, !isFinishing, !isRequestingPermission else { return }
        statusMessage = nil
        let newSessionID = UUID().uuidString.lowercased()
        sessionOffsetMs = 0
        nextSegmentIndex = 0
        bookmarkCount = 0
        elapsedMs = 0
        skippedSilenceMs = 0
        isSilenceDormant = false
        store?.saveSessionState(nil)
        requestPermissionAndCapture(sessionId: newSessionID)
    }

    func pause() {
        guard case .recording(let sessionId) = phase else { return }
        phase = .paused(sessionId: sessionId)
        tearDownActiveEngine(
            interrupted: false,
            deactivateSession: true,
            notifyOthers: true
        ) { [weak self] in
            guard let self else { return }
            self.persistCurrentSessionIfNeeded()
            self.flushTransfers(allowInteractiveRadio: true)
        }
    }

    func resume() {
        guard !isFinishing, !isRequestingPermission else { return }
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
        guard !isFinishing, !isRequestingPermission else { return }
        let wasRecording: Bool
        switch phase {
        case .recording:
            wasRecording = true
        case .paused, .interrupted:
            wasRecording = false
        case .idle:
            return
        }

        phase = .idle
        statusMessage = nil
        isBlackoutStealth = false
        isSilenceDormant = false
        store?.saveSessionState(nil)
        playWatchHaptic(.stop)

        if wasRecording {
            tearDownActiveEngine(
                interrupted: false,
                deactivateSession: true,
                notifyOthers: true
            ) { [weak self] in
                guard let self else { return }
                self.sessionOffsetMs = 0
                self.nextSegmentIndex = 0
                self.elapsedMs = 0
                self.skippedSilenceMs = 0
                self.bookmarkCount = 0
                self.isSilenceDormant = false
                self.flushTransfers(allowInteractiveRadio: true)
            }
        } else {
            captureGeneration &+= 1
            let gen = captureGeneration
            sessionOffsetMs = 0
            nextSegmentIndex = 0
            elapsedMs = 0
            skippedSilenceMs = 0
            bookmarkCount = 0
            isSilenceDormant = false
            hardware.stopCapture(
                invalidateGeneration: gen,
                interrupted: false,
                deactivateSession: true,
                notifyOthers: true
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.flushTransfers(allowInteractiveRadio: true)
                }
            }
        }
    }

    func addBookmark(keepStealth: Bool = false) {
        guard case .recording = phase, let pipeline else { return }
        let atMs = pipeline.recordBookmark()
        bookmarkCount += 1
        refreshElapsedOnce()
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
            let reason = "来电或音频打断，当前片段已封存。点“继续”恢复录音。"
            phase = .interrupted(sessionId: sessionId, reason: reason)
            statusMessage = "录音被打断，已完成片段已安全保存。"
            tearDownActiveEngine(
                interrupted: true,
                deactivateSession: true,
                notifyOthers: false
            ) { [weak self] in
                guard let self else { return }
                self.persistCurrentSessionIfNeeded()
                self.flushTransfers(allowInteractiveRadio: true)
            }
        }
    }

    private func handleAudioRouteOrConfigChange() {
        guard case .recording(let sessionId) = phase else { return }
        // Seal current segment cleanly and attempt seamless hardware format re-attach; if system took mic, mark interrupted.
        tearDownActiveEngine(
            interrupted: false,
            deactivateSession: false,
            notifyOthers: false
        ) { [weak self] in
            guard let self, case .recording(let activeSid) = self.phase, activeSid == sessionId else { return }
            self.beginEngineCapture(sessionId: sessionId, isRouteRecovery: true)
        }
    }

    private func beginEngineCapture(sessionId: String, isRouteRecovery: Bool = false) {
        guard let store else {
            statusMessage = "录音存储未就绪。"
            return
        }
        do {
            try store.ensureCapacityForRecording()
        } catch {
            isBlackoutStealth = false
            phase = nextSegmentIndex > 0
                ? .interrupted(sessionId: sessionId, reason: error.localizedDescription)
                : .idle
            statusMessage = error.localizedDescription
            persistCurrentSessionIfNeeded()
            return
        }

        captureGeneration &+= 1
        let gen = captureGeneration
        var segLimitMs: Int64 = SegmentAudioPipeline.defaultSegmentDurationMs
        #if targetEnvironment(simulator)
        if let overrideMs = ProcessInfo.processInfo.environment["LINGOTRAIL_WATCH_SIM_SEGMENT_MS"].flatMap(Int64.init),
           overrideMs >= 1_000 {
            segLimitMs = overrideMs
        }
        #endif

        self.phase = .recording(sessionId: sessionId)
        if !isRouteRecovery {
            self.isBlackoutStealth = self.isLuminanceReduced
        }
        // Save resumable session metadata so crash recovery knows the active session context
        store.saveSessionState(PersistedWatchSessionState(
            sessionId: sessionId,
            sessionOffsetMs: sessionOffsetMs,
            nextSegmentIndex: nextSegmentIndex,
            bookmarkCount: bookmarkCount,
            skippedSilenceMs: skippedSilenceMs,
            interruptedReason: "上次录音异常中断，点“继续”恢复录音。"
        ))

        let onSealedCallback: @Sendable (Result<SegmentAudioPipeline.SealedOutput, Error>) -> Void = { [weak self] result in
            Task { @MainActor [weak self] in
                self?.handleSealedSegmentResult(result)
            }
        }

        #if targetEnvironment(simulator)
        if let simWAVPath = ProcessInfo.processInfo.environment["LINGOTRAIL_WATCH_SIM_WAV_PATH"],
           !simWAVPath.isEmpty {
            hardware.startSimulatorCapture(
                generation: gen,
                wavURL: URL(fileURLWithPath: simWAVPath),
                directory: store.directory,
                sessionId: sessionId,
                initialOffsetMs: sessionOffsetMs,
                initialIndex: nextSegmentIndex,
                initialSkippedSilenceMs: skippedSilenceMs,
                skipSilenceEnabled: skipSilenceEnabled,
                maxSegmentDurationMs: segLimitMs,
                onSealed: onSealedCallback
            ) { [weak self] res in
                Task { @MainActor [weak self] in
                    guard let self, self.captureGeneration == gen else { return }
                    switch res {
                    case .success(let (pipe, wavFile)):
                        self.simulatorWAVFile = wavFile
                        self.pipeline = pipe
                        self.refreshElapsedOnce()
                        self.startSimulatorWAVFeeder(pipe: pipe)
                        if !isRouteRecovery {
                            self.playWatchHaptic(.start)
                            self.scheduleAutoBlackout(after: Self.initialAutoBlackoutDelay)
                        }
                        self.updateDisplayTimerState()
                    case .failure(let error):
                        self.handleStartCaptureFailure(sessionId: sessionId, error: error)
                    }
                }
            }
            return
        }
        #endif

        hardware.startHardwareCapture(
            generation: gen,
            directory: store.directory,
            sessionId: sessionId,
            initialOffsetMs: sessionOffsetMs,
            initialIndex: nextSegmentIndex,
            initialSkippedSilenceMs: skippedSilenceMs,
            skipSilenceEnabled: skipSilenceEnabled,
            maxSegmentDurationMs: segLimitMs,
            onSealed: onSealedCallback
        ) { [weak self] res in
            Task { @MainActor [weak self] in
                guard let self, self.captureGeneration == gen else { return }
                switch res {
                case .success(let (pipe, engineID)):
                    self.pipeline = pipe
                    self.activeEngineID = engineID
                    self.refreshElapsedOnce()
                    if !isRouteRecovery {
                        self.playWatchHaptic(.start)
                        self.scheduleAutoBlackout(after: Self.initialAutoBlackoutDelay)
                    }
                    self.updateDisplayTimerState()
                case .failure(let error):
                    self.handleStartCaptureFailure(sessionId: sessionId, error: error)
                }
            }
        }
    }

    private func handleStartCaptureFailure(sessionId: String, error: Error) {
        isBlackoutStealth = false
        isSilenceDormant = false
        updateDisplayTimerState()
        if nextSegmentIndex > 0 || sessionOffsetMs > 0 {
            phase = .interrupted(sessionId: sessionId, reason: error.localizedDescription)
            persistCurrentSessionIfNeeded()
        } else {
            phase = .idle
            store?.saveSessionState(nil)
        }
        statusMessage = error.localizedDescription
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
                        pipe.appendRealtimeBuffer(buf)
                    }
                } catch {
                    wav.framePosition = 0
                }
            }
        }
    }
    #endif

    private func tearDownActiveEngine(
        interrupted: Bool,
        deactivateSession: Bool,
        notifyOthers: Bool,
        afterStop: (@MainActor () -> Void)? = nil
    ) {
        isFinishing = true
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
        if let pipe = pipeline {
            let snap = pipe.currentProgress()
            elapsedMs = snap.elapsedMs
            skippedSilenceMs = snap.skippedSilenceMs
        }
        isSilenceDormant = false
        pipeline = nil
        activeEngineID = nil

        captureGeneration &+= 1
        let gen = captureGeneration
        hardware.stopCapture(
            invalidateGeneration: gen,
            interrupted: interrupted,
            deactivateSession: deactivateSession,
            notifyOthers: notifyOthers
        ) { [weak self] next in
            Task { @MainActor [weak self] in
                guard let self, self.captureGeneration == gen else { return }
                self.isFinishing = false
                if let next {
                    self.sessionOffsetMs = next.nextOffsetMs
                    self.nextSegmentIndex = next.nextIndex
                    if self.phase != .idle {
                        self.elapsedMs = next.nextOffsetMs
                        self.skippedSilenceMs = next.nextSkippedMs
                    }
                }
                self.isSilenceDormant = false
                afterStop?()
            }
        }
    }

    private func persistCurrentSessionIfNeeded() {
        guard let store else { return }
        switch phase {
        case .paused(let sessionId):
            store.saveSessionState(PersistedWatchSessionState(
                sessionId: sessionId,
                sessionOffsetMs: sessionOffsetMs,
                nextSegmentIndex: nextSegmentIndex,
                bookmarkCount: bookmarkCount,
                skippedSilenceMs: skippedSilenceMs,
                interruptedReason: nil
            ))
        case .interrupted(let sessionId, let reason):
            store.saveSessionState(PersistedWatchSessionState(
                sessionId: sessionId,
                sessionOffsetMs: sessionOffsetMs,
                nextSegmentIndex: nextSegmentIndex,
                bookmarkCount: bookmarkCount,
                skippedSilenceMs: skippedSilenceMs,
                interruptedReason: reason
            ))
        case .recording(let sessionId):
            store.saveSessionState(PersistedWatchSessionState(
                sessionId: sessionId,
                sessionOffsetMs: sessionOffsetMs,
                nextSegmentIndex: nextSegmentIndex,
                bookmarkCount: bookmarkCount,
                skippedSilenceMs: skippedSilenceMs,
                interruptedReason: "上次录音异常中断，点“继续”恢复录音。"
            ))
        case .idle:
            store.saveSessionState(nil)
        }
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
                if phase != .idle, out.endMs > sessionOffsetMs {
                    sessionOffsetMs = out.endMs
                    nextSegmentIndex = max(nextSegmentIndex, out.index + 1)
                    persistCurrentSessionIfNeeded()
                }
                refreshCounts()
                flushTransfers()
                if case .recording = phase {
                    try store.ensureCapacityForRecording()
                }
            } catch {
                if case .recording(let sid) = phase {
                    phase = .interrupted(sessionId: sid, reason: error.localizedDescription)
                    tearDownActiveEngine(
                        interrupted: true,
                        deactivateSession: true,
                        notifyOthers: false
                    ) { [weak self] in
                        self?.persistCurrentSessionIfNeeded()
                        self?.flushTransfers(allowInteractiveRadio: true)
                    }
                }
                statusMessage = error.localizedDescription
            }

        case .failure(let err):
            if case .recording(let sid) = phase {
                phase = .interrupted(sessionId: sid, reason: err.localizedDescription)
                tearDownActiveEngine(
                    interrupted: true,
                    deactivateSession: true,
                    notifyOthers: false
                ) { [weak self] in
                    self?.persistCurrentSessionIfNeeded()
                    self?.flushTransfers(allowInteractiveRadio: true)
                }
            }
            statusMessage = err.localizedDescription
        }
    }

    private func refreshElapsedOnce() {
        guard let pipe = pipeline else { return }
        let snap = pipe.currentProgress()
        elapsedMs = snap.elapsedMs
        skippedSilenceMs = snap.skippedSilenceMs
        isSilenceDormant = snap.isSilenceDormant
        Self.logger.debug("progress elapsedMs=\(snap.elapsedMs, privacy: .public) skippedMs=\(snap.skippedSilenceMs, privacy: .public) dormant=\(snap.isSilenceDormant, privacy: .public)")
    }

    private func updateDisplayTimerState() {
        let shouldTick = isActivelyRecording && !isBlackoutStealth && !isLuminanceReduced
        Self.logger.debug("updateDisplayTimerState shouldTick=\(shouldTick, privacy: .public) stealth=\(self.isBlackoutStealth, privacy: .public) reduced=\(self.isLuminanceReduced, privacy: .public)")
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

    /// Defers Bluetooth/Wi-Fi file transfers during active recording (unless >50 MiB is queued)
    /// to prevent simultaneous audio+radio peak battery drain on Apple Watch.
    private func flushTransfers(allowInteractiveRadio: Bool = false) {
        guard let store else { return }
        let shouldDeferForBattery = isActivelyRecording
            && !allowInteractiveRadio
            && store.totalStoredBytes < WatchSegmentStore.opportunisticOffloadThresholdBytes
        guard !shouldDeferForBattery else {
            refreshCounts()
            return
        }
        transfer?.enqueuePending(store.pendingDeliverySegments, store: store)
        if allowInteractiveRadio || !isActivelyRecording {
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
