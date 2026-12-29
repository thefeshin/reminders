import Foundation

enum Tone: String, CaseIterable, Identifiable, Sendable {
    case chime
    case bell
    case pulse
    case rise
    case soft
    case alarm
    case silent

    var id: String { rawValue }

    var fileName: String {
        "wr-\(rawValue).wav"
    }
}

enum ToneSynth {
    static let sampleRate: Int = 44_100
    static let channelCount: UInt16 = 1
    static let bitsPerSample: UInt16 = 16
    /// Target peak level: -3 dBFS (~0.7079 of full scale).
    static let targetPeakLinear: Double = pow(10.0, -3.0 / 20.0)

    static func wavData(for tone: Tone) -> Data {
        let samples = synthesizeSamples(for: tone)
        return encodePCM16WAV(samples: samples, sampleRate: sampleRate)
    }

    private static func synthesizeSamples(for tone: Tone) -> [Int16] {
        switch tone {
        case .silent:
            return Array(repeating: 0, count: sampleRate / 2)
        case .chime:
            return finalize(renderChime())
        case .bell:
            return finalize(renderBell())
        case .pulse:
            return finalize(renderPulse())
        case .rise:
            return finalize(renderRise())
        case .soft:
            return finalize(renderSoft())
        case .alarm:
            return finalize(renderAlarm())
        }
    }

    // MARK: - Tone Recipes

    /// Two-note warm sine chime with gentle decay (~1.3 s).
    private static func renderChime() -> [Double] {
        let duration = 1.30
        let count = Int(duration * Double(sampleRate))
        var buf = Array(repeating: 0.0, count: count)
        addToneNote(&buf, start: 0.01, duration: 1.05, freq: 1046.50, amp: 1.0, attack: 0.010, decayRate: 3.8, harmonic2: 0.14)
        addToneNote(&buf, start: 0.18, duration: 1.08, freq: 1318.51, amp: 0.92, attack: 0.010, decayRate: 3.4, harmonic2: 0.12)
        return buf
    }

    /// Inharmonic decaying bell partials (~1.8 s).
    private static func renderBell() -> [Double] {
        let duration = 1.80
        let count = Int(duration * Double(sampleRate))
        var buf = Array(repeating: 0.0, count: count)
        let baseFreq = 880.0
        let partials: [(ratio: Double, amp: Double, decay: Double)] = [
            (1.000, 1.00, 2.6),
            (2.000, 0.45, 3.8),
            (2.756, 0.34, 4.9),
            (4.070, 0.20, 6.2),
            (5.404, 0.14, 7.6),
        ]
        let startIndex = Int(0.01 * Double(sampleRate))
        let attackSamples = Int(0.008 * Double(sampleRate))
        for i in startIndex..<count {
            let t = Double(i - startIndex) / Double(sampleRate)
            let attack = min(1.0, Double(i - startIndex) / Double(max(1, attackSamples)))
            let smoothAttack = attack * attack * (3.0 - 2.0 * attack)
            var value = 0.0
            for p in partials {
                value += p.amp * exp(-p.decay * t) * sin(2.0 * .pi * baseFreq * p.ratio * t)
            }
            buf[i] = value * smoothAttack
        }
        return buf
    }

    /// Three crisp short beeps (~0.85 s).
    private static func renderPulse() -> [Double] {
        let duration = 0.85
        let count = Int(duration * Double(sampleRate))
        var buf = Array(repeating: 0.0, count: count)
        let starts = [0.02, 0.26, 0.50]
        for start in starts {
            addGatedBeep(&buf, start: start, duration: 0.12, freq: 880.0, amp: 1.0, attack: 0.010, release: 0.022, harmonic2: 0.12)
        }
        return buf
    }

    /// Ascending 3-note arpeggio (~1.15 s).
    private static func renderRise() -> [Double] {
        let duration = 1.15
        let count = Int(duration * Double(sampleRate))
        var buf = Array(repeating: 0.0, count: count)
        addToneNote(&buf, start: 0.01, duration: 0.55, freq: 783.99, amp: 0.82, attack: 0.010, decayRate: 5.0, harmonic2: 0.12)
        addToneNote(&buf, start: 0.15, duration: 0.65, freq: 987.77, amp: 0.90, attack: 0.010, decayRate: 4.5, harmonic2: 0.12)
        addToneNote(&buf, start: 0.29, duration: 0.82, freq: 1174.66, amp: 1.00, attack: 0.010, decayRate: 3.6, harmonic2: 0.15)
        return buf
    }

    /// Gentle low tone (~1.1 s).
    private static func renderSoft() -> [Double] {
        let duration = 1.10
        let count = Int(duration * Double(sampleRate))
        var buf = Array(repeating: 0.0, count: count)
        addToneNote(&buf, start: 0.01, duration: 1.04, freq: 293.66, amp: 0.85, attack: 0.045, decayRate: 2.8, harmonic2: 0.06)
        addToneNote(&buf, start: 0.01, duration: 1.04, freq: 440.00, amp: 0.55, attack: 0.055, decayRate: 3.1, harmonic2: 0.04)
        return buf
    }

    /// Repeating urgent alarm bursts (5.6 s, strictly <= 8 s).
    private static func renderAlarm() -> [Double] {
        let duration = 5.60
        let count = Int(duration * Double(sampleRate))
        var buf = Array(repeating: 0.0, count: count)
        for cycle in 0..<4 {
            let cycleStart = 0.02 + Double(cycle) * 1.38
            for pulse in 0..<3 {
                let start = cycleStart + Double(pulse) * 0.20
                addGatedBeep(
                    &buf,
                    start: start,
                    duration: 0.12,
                    freq: 987.77,
                    amp: 1.0,
                    attack: 0.008,
                    release: 0.016,
                    harmonic2: 0.24,
                    harmonic3: 0.14
                )
            }
        }
        return buf
    }

    // MARK: - Synthesis Helpers

    private static func addToneNote(
        _ buffer: inout [Double],
        start: Double,
        duration: Double,
        freq: Double,
        amp: Double,
        attack: Double,
        decayRate: Double,
        harmonic2: Double
    ) {
        let sr = Double(sampleRate)
        let startIdx = max(0, Int(start * sr))
        let length = Int(duration * sr)
        let endIdx = min(buffer.count, startIdx + length)
        let attackSamples = max(1, Int(attack * sr))
        let releaseSamples = max(1, Int(0.025 * sr))

        for i in startIdx..<endIdx {
            let local = i - startIdx
            let remaining = endIdx - 1 - i
            let t = Double(local) / sr

            let att = min(1.0, Double(local) / Double(attackSamples))
            let rel = min(1.0, Double(remaining) / Double(releaseSamples))
            let env = (att * att * (3.0 - 2.0 * att)) * (rel * rel * (3.0 - 2.0 * rel)) * exp(-decayRate * t)

            let phase = 2.0 * .pi * freq * t
            let wave = sin(phase) + harmonic2 * sin(2.0 * phase)
            buffer[i] += amp * env * wave
        }
    }

    private static func addGatedBeep(
        _ buffer: inout [Double],
        start: Double,
        duration: Double,
        freq: Double,
        amp: Double,
        attack: Double,
        release: Double,
        harmonic2: Double = 0,
        harmonic3: Double = 0
    ) {
        let sr = Double(sampleRate)
        let startIdx = max(0, Int(start * sr))
        let length = Int(duration * sr)
        let endIdx = min(buffer.count, startIdx + length)
        let attackSamples = max(1, Int(attack * sr))
        let releaseSamples = max(1, Int(release * sr))

        for i in startIdx..<endIdx {
            let local = i - startIdx
            let remaining = endIdx - 1 - i
            let t = Double(local) / sr

            let att = min(1.0, Double(local) / Double(attackSamples))
            let rel = min(1.0, Double(remaining) / Double(releaseSamples))
            let env = (att * att * (3.0 - 2.0 * att)) * (rel * rel * (3.0 - 2.0 * rel))

            let phase = 2.0 * .pi * freq * t
            let wave = sin(phase)
                + harmonic2 * sin(2.0 * phase)
                + harmonic3 * sin(3.0 * phase)
            buffer[i] += amp * env * wave
        }
    }

    /// Applies edge anti-click fade and peak-normalises to -3 dBFS.
    private static func finalize(_ raw: [Double]) -> [Int16] {
        guard !raw.isEmpty else { return [] }
        var buf = raw

        // Ensure smooth zero-crossing start/end so first and last 64+ samples are near zero.
        let fadeIn = min(512, buf.count / 4)
        let fadeOut = min(768, buf.count / 4)
        if fadeIn > 0 {
            for i in 0..<fadeIn {
                let x = Double(i) / Double(fadeIn)
                buf[i] *= x * x * (3.0 - 2.0 * x)
            }
        }
        if fadeOut > 0 {
            for i in 0..<fadeOut {
                let x = Double(i) / Double(fadeOut)
                let idx = buf.count - 1 - i
                buf[idx] *= x * x * (3.0 - 2.0 * x)
            }
        }

        var maxAbs = 0.0
        for sample in buf {
            let a = abs(sample)
            if a > maxAbs { maxAbs = a }
        }
        guard maxAbs > 0 else {
            return Array(repeating: 0, count: buf.count)
        }

        let scale = (targetPeakLinear * Double(Int16.max)) / maxAbs
        var out = [Int16]()
        out.reserveCapacity(buf.count)
        for sample in buf {
            let scaled = (sample * scale).rounded()
            let clamped = max(Double(Int16.min), min(Double(Int16.max), scaled))
            out.append(Int16(clamped))
        }
        return out
    }

    // MARK: - RIFF/WAVE Encoding

    private static func encodePCM16WAV(samples: [Int16], sampleRate: Int) -> Data {
        let dataSize = UInt32(samples.count * MemoryLayout<Int16>.size)
        let riffChunkSize = UInt32(36) + dataSize
        let sr = UInt32(sampleRate)
        let byteRate = sr * UInt32(channelCount) * UInt32(bitsPerSample / 8)
        let blockAlign = channelCount * (bitsPerSample / 8)

        var data = Data()
        data.reserveCapacity(44 + Int(dataSize))

        data.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        appendLE(&data, riffChunkSize)
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"

        data.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        appendLE(&data, UInt32(16))                       // PCM subchunk size
        appendLE(&data, UInt16(1))                        // PCM format
        appendLE(&data, channelCount)                     // mono
        appendLE(&data, sr)                               // 44100 Hz
        appendLE(&data, byteRate)                         // 88200 B/s
        appendLE(&data, blockAlign)                       // 2 bytes/frame
        appendLE(&data, bitsPerSample)                    // 16 bits

        data.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        appendLE(&data, dataSize)

        for sample in samples {
            appendLE(&data, sample)
        }
        return data
    }

    private static func appendLE<T: FixedWidthInteger>(_ data: inout Data, _ value: T) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { bytes in
            data.append(contentsOf: bytes)
        }
    }
}
