import AVFoundation
import Foundation

/// Theme key-press sound (generic layer):
/// the pack declares sound.type/volume, the
/// app synthesises one short sample per type
/// (no bundled audio files, nothing to push
/// but the declaration) and replays it from
/// a small preloaded player pool -- no
/// per-key allocation, no audio-session
/// grab: .ambient mixes with other audio
/// and follows the silent switch, like the
/// system keyboard click. Unknown type or
/// volume 0 = silent.
enum ThemeSound {
    private static var players: [AVAudioPlayer] = []
    private static var loadedKey = ""
    private static var next = 0
    private static var sessionReady = false

    /// Call on the press path (feedback()):
    /// cheap when off (two comparisons).
    static func play(spec: ThemeSoundSpec?) {
        guard let spec, spec.level > 0 else { return }
        let key = spec.type
        if key != loadedKey {
            guard load(type: key) else {
                loadedKey = key
                players = []
                return
            }
            loadedKey = key
        }
        guard !players.isEmpty else { return }
        if !sessionReady {
            sessionReady = true
            try? AVAudioSession.sharedInstance()
                .setCategory(.ambient,
                             options: .mixWithOthers)
        }
        let player = players[next % players.count]
        next += 1
        player.volume = Float(spec.level)
        player.currentTime = 0
        player.play()
    }

    private static func load(type: String) -> Bool {
        guard let data = sample(type: type)
        else { return false }
        players = (0..<4).compactMap { _ in
            let p = try? AVAudioPlayer(data: data)
            p?.prepareToPlay()
            return p
        }
        return !players.isEmpty
    }

    /// Synthesised mono 22.05kHz 16-bit WAV.
    /// Deterministic noise (LCG) so every
    /// install sounds identical.
    static func sample(type: String) -> Data? {
        let rate = 22050.0
        let seconds: Double
        switch type {
        case "typeball": seconds = 0.09
        case "typewriter": seconds = 0.16
        case "bell": seconds = 0.35
        default: return nil
        }
        let count = Int(rate * seconds)
        var seed: UInt32 = 0x2545F491
        func noise() -> Double {
            seed = seed &* 1664525 &+ 1013904223
            return Double(seed >> 9) / 8388608.0 - 1
        }
        var pcm = Data(capacity: count * 2)
        var lp = 0.0
        for i in 0..<count {
            let t = Double(i) / rate
            let n = noise()
            lp += 0.35 * (n - lp)
            var v = 0.0
            switch type {
            case "typeball":
                // Ball-on-paper clack: sharp
                // noise tick + low thock.
                v = (n - lp) * exp(-t * 260) * 0.9
                    + sin(2 * .pi * 190 * t)
                        * exp(-t * 140) * 0.55
            case "typewriter":
                // Lever strike: broader clatter,
                // metallic ping, body thud.
                v = (n - lp) * exp(-t * 120) * 0.8
                    + lp * exp(-t * 60) * 0.5
                    + sin(2 * .pi * 2350 * t)
                        * exp(-t * 90) * 0.18
                    + sin(2 * .pi * 140 * t)
                        * exp(-t * 70) * 0.5
            default: // bell
                // Soft bell + snow hush, kept
                // quiet: fast attack, long tail.
                v = (sin(2 * .pi * 1568 * t) * 0.5
                    + sin(2 * .pi * 2093 * t) * 0.28
                    + sin(2 * .pi * 2637 * t) * 0.14)
                    * exp(-t * 14) * 0.6
                    + lp * exp(-t * 90) * 0.08
            }
            let s = Int16(max(-1, min(1, v)) * 32767)
            pcm.append(UInt8(s & 0xff))
            pcm.append(UInt8((s >> 8) & 0xff))
        }
        var wav = Data()
        func tag(_ s: String) {
            wav.append(Data(s.utf8))
        }
        func u32(_ v: UInt32) {
            withUnsafeBytes(of: v.littleEndian) {
                wav.append(Data($0))
            }
        }
        func u16(_ v: UInt16) {
            withUnsafeBytes(of: v.littleEndian) {
                wav.append(Data($0))
            }
        }
        tag("RIFF"); u32(UInt32(36 + pcm.count))
        tag("WAVEfmt "); u32(16); u16(1); u16(1)
        u32(UInt32(rate)); u32(UInt32(rate) * 2)
        u16(2); u16(16)
        tag("data"); u32(UInt32(pcm.count))
        wav.append(pcm)
        return wav
    }
}
