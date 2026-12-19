import CoreAudio
import AudioToolbox
import Foundation

/// Captures one app's audio with a Core Audio process tap (macOS 14.2+),
/// mutes the original, and re-plays it at a custom gain on a chosen output device.
///
/// Battery: a tap only exists while an app is NOT at 100% / default device.
/// The original audio is muted *only while tapped* (`.mutedWhenTapped`), so if
/// anything goes wrong the app simply plays normally again.
/// Per-app sound presets, applied as biquad filters inside the tap (no extra CPU when off).
enum EQPreset: String, Codable, CaseIterable, Identifiable {
    case voice, bass, treble
    var id: String { rawValue }
    var title: String {
        switch self {
        case .voice: return "Voice Boost"
        case .bass: return "Bass"
        case .treble: return "Treble"
        }
    }
    var symbol: String {
        switch self {
        case .voice: return "person.wave.2.fill"
        case .bass: return "speaker.wave.3.fill"
        case .treble: return "waveform.path"
        }
    }
}

/// RBJ audio-EQ-cookbook biquads.
enum Biquad {
    /// Returns [b0, b1, b2, a1, a2] normalised by a0.
    static func coeffs(_ kind: String, f: Double, q: Double, gainDB: Double, sr: Double) -> [Float] {
        let w0 = 2 * Double.pi * f / sr, cw = cos(w0), sw = sin(w0)
        let A = pow(10, gainDB / 40), alpha = sw / (2 * q)
        var b0 = 1.0, b1 = 0.0, b2 = 0.0, a0 = 1.0, a1 = 0.0, a2 = 0.0
        switch kind {
        case "hp":
            b0 = (1 + cw) / 2; b1 = -(1 + cw); b2 = (1 + cw) / 2
            a0 = 1 + alpha; a1 = -2 * cw; a2 = 1 - alpha
        case "peak":
            b0 = 1 + alpha * A; b1 = -2 * cw; b2 = 1 - alpha * A
            a0 = 1 + alpha / A; a1 = -2 * cw; a2 = 1 - alpha / A
        case "lowshelf":
            let s2 = 2 * sqrt(A) * alpha
            b0 = A * ((A + 1) - (A - 1) * cw + s2); b1 = 2 * A * ((A - 1) - (A + 1) * cw); b2 = A * ((A + 1) - (A - 1) * cw - s2)
            a0 = (A + 1) + (A - 1) * cw + s2; a1 = -2 * ((A - 1) + (A + 1) * cw); a2 = (A + 1) + (A - 1) * cw - s2
        case "highshelf":
            let s2 = 2 * sqrt(A) * alpha
            b0 = A * ((A + 1) + (A - 1) * cw + s2); b1 = -2 * A * ((A - 1) + (A + 1) * cw); b2 = A * ((A + 1) + (A - 1) * cw - s2)
            a0 = (A + 1) - (A - 1) * cw + s2; a1 = 2 * ((A - 1) - (A + 1) * cw); a2 = (A + 1) - (A - 1) * cw - s2
        default: break
        }
        return [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0].map(Float.init)
    }

    static func stages(for preset: EQPreset, sr: Double) -> [[Float]] {
        switch preset {
        case .voice:
            return [coeffs("hp", f: 110, q: 0.707, gainDB: 0, sr: sr),
                    coeffs("lowshelf", f: 250, q: 0.707, gainDB: -3, sr: sr),
                    coeffs("peak", f: 2800, q: 0.9, gainDB: 6, sr: sr)]
        case .bass:
            return [coeffs("lowshelf", f: 110, q: 0.707, gainDB: 7, sr: sr)]
        case .treble:
            return [coeffs("highshelf", f: 6000, q: 0.707, gainDB: 6, sr: sr)]
        }
    }
}

final class AppAudioTap {
    enum TapError: Error { case createTap(OSStatus), createAggregate(OSStatus), createIOProc(OSStatus), start(OSStatus) }

    let processObjects: [AudioObjectID]
    let outputUID: String

    private var tapID: AudioObjectID = .unknown
    private var aggregateID: AudioObjectID = .unknown
    private var ioProcID: AudioDeviceIOProcID?

    /// Read on the real-time thread; written from main. Plain aligned loads/stores are atomic on arm64/x86_64.
    private let gainPtr = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    private let peakPtr = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    // EQ: up to 3 stages × 5 coefficients; state: 16 channels × 3 stages × 4 (x1, x2, y1, y2)
    static let maxStages = 3, maxChannels = 16
    private let eqCount = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
    private let eqCoeffs = UnsafeMutablePointer<Float>.allocate(capacity: 3 * 5)
    private let eqState = UnsafeMutablePointer<Float>.allocate(capacity: 16 * 3 * 4)
    private(set) var eq: EQPreset?

    var gain: Float {
        get { gainPtr.pointee }
        set { gainPtr.pointee = max(0, min(newValue, 2)) }
    }

    /// Highest absolute sample seen since the tap started (used to detect a missing permission).
    var peakSinceStart: Float { peakPtr.pointee }

    init(processObjects: [AudioObjectID], outputUID: String, gain: Float) throws {
        self.processObjects = processObjects
        self.outputUID = outputUID
        gainPtr.initialize(to: gain)
        peakPtr.initialize(to: 0)
        eqCount.initialize(to: 0)
        eqCoeffs.initialize(repeating: 0, count: 15)
        eqState.initialize(repeating: 0, count: 16 * 3 * 4)
        do { try build() } catch { invalidate(); throw error }
    }

    deinit {
        invalidate()
        gainPtr.deallocate()
        peakPtr.deallocate()
        eqCount.deallocate()
        eqCoeffs.deallocate()
        eqState.deallocate()
    }

    private func build() throws {
        // 1. Process tap
        let desc = CATapDescription(stereoMixdownOfProcesses: processObjects)
        desc.uuid = UUID()
        desc.name = "D-Tools"
        desc.isPrivate = true
        desc.muteBehavior = CATapMuteBehavior.mutedWhenTapped

        var newTap: AudioObjectID = .unknown
        var err = AudioHardwareCreateProcessTap(desc, &newTap)
        guard err == noErr else { throw TapError.createTap(err) }
        tapID = newTap

        // 2. Private aggregate device: output device + our tap as input
        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "D-Tools Mixer",
            kAudioAggregateDeviceUIDKey: "world.dewey.dtools.agg.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputUID]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: desc.uuid.uuidString
                ]
            ]
        ]
        var newAgg: AudioObjectID = .unknown
        err = AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &newAgg)
        guard err == noErr else { throw TapError.createAggregate(err) }
        aggregateID = newAgg

        // 3. Real-time IO: copy tap input -> device output with gain
        let gain = gainPtr
        let peak = peakPtr
        let eqN = eqCount, eqC = eqCoeffs, eqS = eqState
        var procID: AudioDeviceIOProcID?
        err = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil) { _, inInput, _, outOutput, _ in
            let input = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInput))
            let output = UnsafeMutableAudioBufferListPointer(outOutput)
            AppAudioTap.render(input: input, output: output, gain: gain.pointee, peak: peak,
                               eqStages: Int(eqN.pointee), eqCoeffs: eqC, eqState: eqS)
        }
        guard err == noErr, let procID else { throw TapError.createIOProc(err) }
        ioProcID = procID

        err = AudioDeviceStart(aggregateID, procID)
        guard err == noErr else { throw TapError.start(err) }
    }

    func setEQ(_ preset: EQPreset?) {
        eq = preset
        guard let preset else { eqCount.pointee = 0; return }
        var sr: Float64 = aggregateID.get(kAudioDevicePropertyNominalSampleRate, default: Float64(48000))
        if sr < 8000 { sr = 48000 }
        let stages = Biquad.stages(for: preset, sr: sr)
        eqCount.pointee = 0                       // disable while we swap coefficients
        eqState.update(repeating: 0, count: 16 * 3 * 4)
        for (i, st) in stages.prefix(Self.maxStages).enumerated() {
            for j in 0..<5 { eqCoeffs[i * 5 + j] = st[j] }
        }
        eqCount.pointee = Int32(min(stages.count, Self.maxStages))
    }

    func invalidate() {
        if aggregateID != .unknown {
            if let ioProcID {
                AudioDeviceStop(aggregateID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        ioProcID = nil
        aggregateID = .unknown
        if tapID != .unknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = .unknown
        }
    }

    /// Real-time safe: no allocation, no locks, no Objective-C.
    private static func render(input: UnsafeMutableAudioBufferListPointer,
                               output: UnsafeMutableAudioBufferListPointer,
                               gain: Float,
                               peak: UnsafeMutablePointer<Float>,
                               eqStages: Int,
                               eqCoeffs: UnsafeMutablePointer<Float>,
                               eqState: UnsafeMutablePointer<Float>) {
        // Silence every output buffer first.
        for buf in output {
            if let d = buf.mData { memset(d, 0, Int(buf.mDataByteSize)) }
        }

        var inChannels = 0
        for buf in input { inChannels += Int(buf.mNumberChannels) }
        guard inChannels > 0 else { return }

        let clip = gain > 1.0
        var localPeak = peak.pointee
        var outChannelBase = 0

        for obuf in output {
            let oCh = max(1, Int(obuf.mNumberChannels))
            defer { outChannelBase += oCh }
            guard let od = obuf.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let oFrames = Int(obuf.mDataByteSize) / (MemoryLayout<Float>.size * oCh)

            for c in 0..<oCh {
                let globalOut = outChannelBase + c
                // Map: output ch N <- input ch N; mono input feeds all; extra output channels stay silent.
                let src: Int
                if inChannels == 1 { src = 0 }
                else if globalOut < inChannels { src = globalOut }
                else { continue }

                // Locate source buffer / channel.
                var acc = 0
                for ibuf in input {
                    let n = Int(ibuf.mNumberChannels)
                    if src < acc + n {
                        guard n > 0, let sd = ibuf.mData?.assumingMemoryBound(to: Float.self) else { break }
                        let offset = src - acc
                        let sFrames = Int(ibuf.mDataByteSize) / (MemoryLayout<Float>.size * n)
                        let frames = min(oFrames, sFrames)
                        var f = 0
                        let stIdx = min(globalOut, AppAudioTap.maxChannels - 1) * AppAudioTap.maxStages * 4
                        let doClip = clip || eqStages > 0
                        while f < frames {
                            let s = sd[f * n + offset]
                            let a = abs(s)
                            if a > localPeak { localPeak = a }
                            var v = s * gain
                            var k = 0
                            while k < eqStages {
                                let co = eqCoeffs + k * 5
                                let st = eqState + stIdx + k * 4
                                let y = co[0] * v + co[1] * st[0] + co[2] * st[1] - co[3] * st[2] - co[4] * st[3]
                                st[1] = st[0]; st[0] = v
                                st[3] = st[2]; st[2] = y
                                v = y
                                k += 1
                            }
                            if doClip { v = min(1, max(-1, v)) }
                            od[f * oCh + c] = v
                            f += 1
                        }
                        break
                    }
                    acc += n
                }
            }
        }
        peak.pointee = localPeak
    }
}
