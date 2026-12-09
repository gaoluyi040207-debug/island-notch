import AVFoundation
import Foundation

/// Built-in 8-bit synthesizer: square / triangle / noise voices rendered into PCM buffers.
final class SoundEngine {
    static let shared = SoundEngine()

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    private var cache: [SoundCategory: AVAudioPCMBuffer] = [:]
    private var lastPlayed: [SoundCategory: Date] = [:]
    var isMuted: () -> Bool = { false }

    private init() {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    enum Wave { case square(duty: Double), triangle, noise }
    struct Note { var freq: Double; var dur: Double; var wave: Wave = .square(duty: 0.5); var vol: Double = 1; var slideTo: Double? = nil }

    static func midi(_ n: Double) -> Double { 440 * pow(2, (n - 69) / 12) }

    private func score(_ c: SoundCategory) -> [Note] {
        let m = SoundEngine.midi
        switch c {
        case .sessionStart:
            return [Note(freq: m(72), dur: 0.07, wave: .square(duty: 0.25)), Note(freq: m(79), dur: 0.12, wave: .square(duty: 0.25))]
        case .taskAcknowledge:
            return [Note(freq: m(84), dur: 0.035, wave: .square(duty: 0.125), vol: 0.6)]
        case .inputRequired:
            return [Note(freq: m(81), dur: 0.08), Note(freq: 0, dur: 0.05), Note(freq: m(81), dur: 0.08), Note(freq: m(88), dur: 0.14)]
        case .taskComplete:
            return [Note(freq: m(72), dur: 0.06, wave: .square(duty: 0.25)), Note(freq: m(76), dur: 0.06, wave: .square(duty: 0.25)),
                    Note(freq: m(79), dur: 0.06, wave: .square(duty: 0.25)), Note(freq: m(84), dur: 0.2, wave: .triangle)]
        case .taskError:
            return [Note(freq: m(67), dur: 0.1), Note(freq: m(63), dur: 0.1), Note(freq: m(58), dur: 0.22, wave: .triangle)]
        case .resourceLimit:
            return [Note(freq: m(48), dur: 0.25, wave: .square(duty: 0.5), vol: 0.8, slideTo: m(43))]
        case .idleReminder:
            return [Note(freq: m(88), dur: 0.05, wave: .triangle), Note(freq: m(84), dur: 0.12, wave: .triangle)]
        case .userSpam:
            return (0..<6).map { Note(freq: m($0 % 2 == 0 ? 84 : 91), dur: 0.03, wave: .square(duty: 0.125), vol: 0.7) }
        }
    }

    private func render(_ notes: [Note]) -> AVAudioPCMBuffer {
        let sr = format.sampleRate
        let total = AVAudioFrameCount(notes.reduce(0) { $0 + $1.dur } * sr + sr * 0.02)
        let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: total)!
        buf.frameLength = total
        let out = buf.floatChannelData![0]
        var idx = 0
        var phase = 0.0
        var lfsr: UInt16 = 0xACE1
        for n in notes {
            let count = Int(n.dur * sr)
            for i in 0..<count {
                let t = Double(i) / Double(count)
                let f = n.slideTo.map { n.freq + ($0 - n.freq) * t } ?? n.freq
                // Short attack, linear decay tail — classic chip envelope.
                let env = min(1, Double(i) / (sr * 0.004)) * (t < 0.7 ? 1 : (1 - (t - 0.7) / 0.3))
                var s = 0.0
                if f > 0 {
                    phase += f / sr
                    phase -= floor(phase)
                    switch n.wave {
                    case .square(let duty): s = phase < duty ? 1 : -1
                    case .triangle: s = 4 * abs(phase - 0.5) - 1
                    case .noise:
                        let bit = ((lfsr >> 0) ^ (lfsr >> 2) ^ (lfsr >> 3) ^ (lfsr >> 5)) & 1
                        lfsr = (lfsr >> 1) | (bit << 15)
                        s = Double(lfsr & 1) * 2 - 1
                    }
                }
                if idx < Int(total) { out[idx] = Float(s * env * n.vol * 0.22) }
                idx += 1
            }
        }
        while idx < Int(total) { out[idx] = 0; idx += 1 }
        return buf
    }

    func play(_ c: SoundCategory, force: Bool = false) {
        let s = AppSettings.shared
        if !force {
            guard s.soundEnabled, s.isSoundEnabled(c), !isMuted() else { return }
            if let last = lastPlayed[c], Date().timeIntervalSince(last) < 0.35 { return }
        }
        lastPlayed[c] = Date()
        let buffer = cache[c] ?? render(score(c))
        cache[c] = buffer
        do {
            if !engine.isRunning { try engine.start() }
            player.volume = Float(s.soundVolume)
            player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
            if !player.isPlaying { player.play() }
        } catch {
            NSLog("Island sound error: \(error)")
        }
    }
}
