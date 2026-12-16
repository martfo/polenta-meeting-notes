// Keeps the other side of the call recording for the whole meeting. The
// process tap can go deaf: it keeps delivering buffers, but every sample is
// an exact zero while the call app plays the far side into the person's ears.
// Seen once with a Bluetooth headset that connected seconds before the
// recording began and a call app that started its output after the tap; the
// tap still heard other apps, never the call. Left alone, the far side of the
// meeting is silently lost.
//
// The watchdog notices exact digital silence from the tap while another app
// is playing audio, asks for the tap to be rebuilt (backing off, so a call
// where nobody on the far side speaks costs a rebuild now and then, nothing
// more), and says when to warn the person. A working tap carries a noise
// floor: across real calls the longest run of exact zeros while the call
// was live was under half a minute. Pure logic, decided on a timer tick, so it
// is tested without real audio.

import Foundation

public struct SystemAudioVerdict: Equatable {
    /// Destroy the tap and create it again now.
    public let rebuild: Bool
    /// Tell the person the call audio is not being recorded.
    public let warn: Bool

    public init(rebuild: Bool, warn: Bool) {
        self.rebuild = rebuild
        self.warn = warn
    }
}

public enum SystemAudioWatchdog {
    /// Exact zeros this long, while another app plays audio, mean the tap has
    /// stopped hearing it.
    public static let deafSeconds: TimeInterval = 30
    /// Shown to the person after this long; a first rebuild that recovers
    /// (the hoped-for case) passes without alarm.
    public static let warnSeconds: TimeInterval = 60
    /// Rebuilds back off from `deafSeconds`, doubling, up to this gap.
    public static let maxRetrySeconds: TimeInterval = 240

    /// Decide, at `now`, what to do about the system audio tap.
    ///
    /// - `lastSoundAt`: when the tap last delivered a non-zero sample, or nil
    ///   if it has delivered none since recording started.
    /// - `playingSince`: since when another app has been playing audio without
    ///   a break, or nil if none is playing now.
    /// - `startedAt`: when recording started.
    /// - `lastRebuildAt`: when the tap was last rebuilt, or nil for never.
    /// - `rebuildsSinceSound`: rebuilds since the tap last delivered sound.
    public static func check(
        now: TimeInterval,
        lastSoundAt: TimeInterval?,
        playingSince: TimeInterval?,
        startedAt: TimeInterval,
        lastRebuildAt: TimeInterval?,
        rebuildsSinceSound: Int
    ) -> SystemAudioVerdict {
        // Nothing else playing: silence from the tap is the truth (an
        // in-person meeting, a pause before the call starts).
        guard let playingSince else { return SystemAudioVerdict(rebuild: false, warn: false) }
        let silentSince = max(lastSoundAt ?? startedAt, playingSince, startedAt)
        let silentFor = now - silentSince
        let exponent = min(max(rebuildsSinceSound, 0), 8)
        let retryGap = min(deafSeconds * pow(2, Double(exponent)), maxRetrySeconds)
        let sinceRebuild = now - max(lastRebuildAt ?? silentSince, silentSince)
        return SystemAudioVerdict(
            rebuild: silentFor >= deafSeconds && sinceRebuild >= retryGap,
            warn: silentFor >= warnSeconds)
    }

    /// True if any sample is not an exact zero. A deaf tap delivers exact
    /// zeros; a live one, even in a pause, carries a noise floor or dither.
    public static func hasSound(_ samples: [Float]) -> Bool {
        samples.contains { $0 != 0 }
    }
}
