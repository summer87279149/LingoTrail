import Foundation

/// Fixed-capacity Float32 circular ring buffer in RAM holding the most recent `capacity` 16 kHz samples
/// (default 1.5s = 24,000 samples = 96 KB) with zero runtime heap allocations after initialization.
nonisolated final class PreRollRingBuffer {
    private var storage: [Float]
    private var writeIndex: Int = 0
    private(set) var count: Int = 0

    let capacity: Int

    init(capacity: Int = 24_000) {
        self.capacity = max(1, capacity)
        self.storage = [Float](repeating: 0, count: max(1, capacity))
    }

    func reset() {
        writeIndex = 0
        count = 0
    }

    /// Appends `sampleCount` samples into the ring buffer, overwriting the oldest samples when full.
    /// Returns the number of oldest samples evicted (truly discarded silence).
    @discardableResult
    func append(samples: UnsafePointer<Float>, count sampleCount: Int) -> Int64 {
        guard sampleCount > 0 else { return 0 }
        let evicted: Int64
        if count + sampleCount > capacity {
            evicted = Int64(count + sampleCount - capacity)
        } else {
            evicted = 0
        }

        if sampleCount >= capacity {
            let tailStart = sampleCount - capacity
            storage.withUnsafeMutableBufferPointer { dst in
                guard let base = dst.baseAddress else { return }
                base.update(from: samples.advanced(by: tailStart), count: capacity)
            }
            writeIndex = 0
            count = capacity
            return evicted
        }

        let firstChunk = min(sampleCount, capacity - writeIndex)
        let secondChunk = sampleCount - firstChunk
        storage.withUnsafeMutableBufferPointer { dst in
            guard let base = dst.baseAddress else { return }
            base.advanced(by: writeIndex).update(from: samples, count: firstChunk)
            if secondChunk > 0 {
                base.update(from: samples.advanced(by: firstChunk), count: secondChunk)
            }
        }
        writeIndex = (writeIndex + sampleCount) % capacity
        count = min(capacity, count + sampleCount)
        return evicted
    }

    /// Emits all buffered samples in strict chronological order (at most 2 contiguous spans) and clears the buffer.
    func drain(to consumer: (UnsafeBufferPointer<Float>) throws -> Void) rethrows -> Int64 {
        guard count > 0 else { return 0 }
        let drained = Int64(count)
        let startIndex = (writeIndex - count + capacity) % capacity
        try storage.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            if startIndex + count <= capacity {
                try consumer(UnsafeBufferPointer(start: base.advanced(by: startIndex), count: count))
            } else {
                let firstCount = capacity - startIndex
                let secondCount = count - firstCount
                try consumer(UnsafeBufferPointer(start: base.advanced(by: startIndex), count: firstCount))
                if secondCount > 0 {
                    try consumer(UnsafeBufferPointer(start: base, count: secondCount))
                }
            }
        }
        writeIndex = 0
        count = 0
        return drained
    }
}

/// Ultra-lightweight adaptive voice-activity gate for 16 kHz mono Float32 PCM audio.
/// - Tracks ambient room noise floor continuously using a 104 Hz DC/sub-bass blocker (blocks wrist bumps & AC rumble).
/// - Starts dormant (writing nothing to flash) until speech triggers, then flushes the last 1.5s from `PreRollRingBuffer`
///   so opening syllables are never clipped.
/// - Keeps writing for a 5.0-second hangover after speech stops so natural sentence pauses stay intact before sleeping.
nonisolated final class SmartSilenceGate {
    enum State: Equatable, Sendable {
        case sleeping
        case activeWriting
    }

    let sampleRate: Double
    let microWindowSamples: Int
    let hangoverSamples: Int
    let absMinSpeechRMS: Float
    let snrMultiplier: Float
    let minFloorRMS: Float
    let maxFloorRMS: Float
    let minWakeConsecutiveWindows: Int

    var isEnabled: Bool
    private(set) var state: State
    private(set) var noiseFloorRMS: Float = 0.003 // ~ -50.5 dBFS initial quiet indoor estimate
    private(set) var skippedSilenceSamples: Int64 = 0

    private let ringBuffer: PreRollRingBuffer
    private var hangoverRemaining: Int = 0
    private var wakeStreak: Int = 0
    private var prevInputSample: Float = 0
    private var prevFilteredSample: Float = 0
    private var windowMinRMS: Float = .greatestFiniteMagnitude
    private var windowSamplesAccumulated: Int = 0
    private let minTrackWindowSamples: Int

    init(
        isEnabled: Bool = true,
        sampleRate: Double = 16_000.0,
        preRollSeconds: Double = 1.5,
        hangoverSeconds: Double = 5.0,
        absMinSpeechRMS: Float = 0.006,
        snrMultiplier: Float = 2.6,
        minFloorRMS: Float = 0.0012,
        maxFloorRMS: Float = 0.022,
        minWakeConsecutiveWindows: Int = 3
    ) {
        self.isEnabled = isEnabled
        self.sampleRate = sampleRate
        self.microWindowSamples = max(160, Int((sampleRate * 0.03).rounded())) // 30 ms (3 windows = 90 ms sustained onset)
        self.hangoverSamples = max(1_600, Int((sampleRate * hangoverSeconds).rounded()))
        self.absMinSpeechRMS = absMinSpeechRMS
        self.snrMultiplier = snrMultiplier
        self.minFloorRMS = minFloorRMS
        self.maxFloorRMS = maxFloorRMS
        self.minWakeConsecutiveWindows = max(1, minWakeConsecutiveWindows)
        self.minTrackWindowSamples = max(1_600, Int((sampleRate * 1.5).rounded()))
        self.ringBuffer = PreRollRingBuffer(capacity: max(1_600, Int((sampleRate * preRollSeconds).rounded())))
        self.state = isEnabled ? .sleeping : .activeWriting
    }

    var isDormant: Bool {
        isEnabled && state == .sleeping
    }

    var currentSpeechThreshold: Float {
        max(absMinSpeechRMS, min(0.055, noiseFloorRMS * snrMultiplier))
    }

    var skippedSilenceMs: Int64 {
        Int64(((Double(skippedSilenceSamples) / sampleRate) * 1000.0).rounded())
    }

    /// Dynamically toggles silence skipping. Disabling mid-session immediately wakes and flushes any buffered pre-roll.
    func setEnabled(
        _ enabled: Bool,
        emitPreRoll: (UnsafeBufferPointer<Float>) throws -> Void
    ) rethrows {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        if !enabled {
            if state == .sleeping {
                state = .activeWriting
                hangoverRemaining = hangoverSamples
                wakeStreak = 0
                _ = try ringBuffer.drain(to: emitPreRoll)
            }
        } else {
            if state == .activeWriting && hangoverRemaining <= 0 {
                hangoverRemaining = hangoverSamples
            }
        }
    }

    /// Forces writing to wake (e.g., on user Double-Tap bookmark) and flushes the 1.5s pre-roll so the marked moment is saved.
    func forceWake(emitPreRoll: (UnsafeBufferPointer<Float>) throws -> Void) rethrows {
        guard state == .sleeping else {
            hangoverRemaining = max(hangoverRemaining, hangoverSamples)
            return
        }
        state = .activeWriting
        hangoverRemaining = hangoverSamples
        wakeStreak = 0
        _ = try ringBuffer.drain(to: emitPreRoll)
    }

    /// Accounts for any unwritten pre-roll audio still in RAM when pausing or stopping while dormant.
    func discardPendingPreRollAtStop() {
        let remaining = Int64(ringBuffer.count)
        if remaining > 0 {
            skippedSilenceSamples += remaining
            ringBuffer.reset()
        }
        wakeStreak = 0
    }

    /// Evaluates incoming 16 kHz mono Float32 samples in 40 ms micro-windows.
    /// Zero heap allocations. Preserves 1.5s pre-roll on wake and 5.0s trailing hangover before sleeping.
    func process(
        samples: UnsafePointer<Float>,
        count: Int,
        emitPreRoll: (UnsafeBufferPointer<Float>) throws -> Void,
        emitLive: (UnsafeBufferPointer<Float>) throws -> Void,
        onSleep: () throws -> Void
    ) rethrows {
        guard count > 0 else { return }

        if !isEnabled {
            if ringBuffer.count > 0 {
                _ = try ringBuffer.drain(to: emitPreRoll)
            }
            state = .activeWriting
            try emitLive(UnsafeBufferPointer(start: samples, count: count))
            return
        }

        var offset = 0
        var activeSpanStart: Int? = (state == .activeWriting) ? 0 : nil

        while offset < count {
            let stepCount = min(microWindowSamples, count - offset)
            let rms = highPassRMS(samples: samples.advanced(by: offset), count: stepCount)
            updateMinimumTracker(rms: rms, samples: stepCount)
            let threshold = currentSpeechThreshold

            if state == .sleeping {
                let isAboveThreshold = rms >= threshold

                if isAboveThreshold {
                    wakeStreak += 1
                } else {
                    wakeStreak = 0
                    adaptNoiseFloorWhileSleeping(rms: rms)
                }

                if wakeStreak >= minWakeConsecutiveWindows {
                    state = .activeWriting
                    hangoverRemaining = hangoverSamples
                    wakeStreak = 0
                    _ = try ringBuffer.drain(to: emitPreRoll)
                    activeSpanStart = offset
                } else {
                    let evicted = ringBuffer.append(samples: samples.advanced(by: offset), count: stepCount)
                    skippedSilenceSamples += evicted
                }
            } else {
                // Currently .activeWriting
                if rms >= threshold {
                    hangoverRemaining = hangoverSamples
                } else {
                    if rms < (threshold * 0.7) {
                        adaptNoiseFloorWhileActive(rms: rms)
                    }
                    hangoverRemaining -= stepCount
                    if hangoverRemaining <= 0 {
                        // Emit everything up through the end of the completed 5s hangover before sleeping.
                        let spanEnd = offset + stepCount
                        if let spanStart = activeSpanStart, spanEnd > spanStart {
                            try emitLive(UnsafeBufferPointer(start: samples.advanced(by: spanStart), count: spanEnd - spanStart))
                        }
                        activeSpanStart = nil
                        hangoverRemaining = 0
                        wakeStreak = 0
                        state = .sleeping
                        try onSleep()
                    }
                }
            }

            offset += stepCount
        }

        if let spanStart = activeSpanStart, count > spanStart {
            try emitLive(UnsafeBufferPointer(start: samples.advanced(by: spanStart), count: count - spanStart))
        }
    }

    /// 1st-order high-pass filter (`alpha = 0.96` => `fc ≈ 104 Hz` @ 16 kHz) that removes DC offset
    /// and sub-bass sleeve/wrist thumps without attenuating human voice harmonics.
    private func highPassRMS(samples: UnsafePointer<Float>, count: Int) -> Float {
        guard count > 0 else { return 0 }
        let alpha: Float = 0.96
        var prevIn = prevInputSample
        var prevOut = prevFilteredSample
        var sumSquares: Double = 0
        for i in 0..<count {
            let x = samples[i]
            let y = alpha * (prevOut + x - prevIn)
            prevIn = x
            prevOut = y
            let dy = Double(y)
            sumSquares += dy * dy
        }
        prevInputSample = prevIn
        prevFilteredSample = prevOut
        return Float(sqrt(sumSquares / Double(count)))
    }

    private func adaptNoiseFloorWhileSleeping(rms: Float) {
        let clamped = max(minFloorRMS, min(maxFloorRMS, rms))
        if clamped < noiseFloorRMS {
            noiseFloorRMS = noiseFloorRMS * 0.88 + clamped * 0.12
        } else if clamped < noiseFloorRMS * 1.9 {
            noiseFloorRMS = noiseFloorRMS * 0.985 + clamped * 0.015
        }
        noiseFloorRMS = max(minFloorRMS, min(maxFloorRMS, noiseFloorRMS))
    }

    private func adaptNoiseFloorWhileActive(rms: Float) {
        let clamped = max(minFloorRMS, min(maxFloorRMS, rms))
        if clamped < noiseFloorRMS {
            noiseFloorRMS = noiseFloorRMS * 0.90 + clamped * 0.10
        } else {
            noiseFloorRMS = noiseFloorRMS * 0.992 + clamped * 0.008
        }
        noiseFloorRMS = max(minFloorRMS, min(maxFloorRMS, noiseFloorRMS))
    }

    /// Minimum-statistics tracker over 1.5s windows: if *every* 40 ms slice for 1.5s stays elevated
    /// (steady AC / fan hum), the noise floor rises cleanly to suppress it; normal speech always has
    /// inter-syllable dips so speech never falsely raises `noiseFloorRMS`.
    private func updateMinimumTracker(rms: Float, samples: Int) {
        if rms < windowMinRMS {
            windowMinRMS = rms
        }
        windowSamplesAccumulated += samples
        if windowSamplesAccumulated >= minTrackWindowSamples {
            let candidate = max(minFloorRMS, min(maxFloorRMS, windowMinRMS))
            if candidate > noiseFloorRMS {
                noiseFloorRMS = noiseFloorRMS * 0.35 + candidate * 0.65
            } else {
                noiseFloorRMS = noiseFloorRMS * 0.60 + candidate * 0.40
            }
            noiseFloorRMS = max(minFloorRMS, min(maxFloorRMS, noiseFloorRMS))
            windowMinRMS = .greatestFiniteMagnitude
            windowSamplesAccumulated = 0
        }
    }
}
