// The "has the meeting ended?" reminder. A recording left running after a
// call or a meeting ends records only silence; once both the microphone and
// the call audio have been quiet for a few minutes, a pop-up asks whether to
// stop. The recording never stops on the pop-up alone: the user clicks Stop,
// or (for a calendar meeting past its end) AutoStop stops it later if the
// pop-up is left unanswered. Pure logic, driven by a timer tick, so it is
// tested without real audio.

import Foundation

public struct StopReminder: Equatable {
    public enum Action: Equatable {
        case none
        case show
        case hide
    }

    public enum State: Equatable {
        /// Recording, with sound recently: waiting for a long quiet.
        case watching
        /// The pop-up is up.
        case showing
        /// The user chose to keep recording. No new pop-up, and no automatic
        /// stop for quiet, until there is sound again.
        case kept
    }

    /// How long the recording must hear only silence before the pop-up.
    public static let remindAfter: TimeInterval = 5 * 60

    public private(set) var state: State = .watching

    public init() {}

    /// Called on every tick with how long both channels have been quiet.
    public mutating func update(
        quietSeconds: TimeInterval, remindAfter: TimeInterval = Self.remindAfter
    ) -> Action {
        let quiet = quietSeconds >= remindAfter
        switch state {
        case .watching where quiet:
            state = .showing
            return .show
        case .showing where !quiet:
            // Someone spoke again: the meeting is still going.
            state = .watching
            return .hide
        case .kept where !quiet:
            // Sound again after "keep": watch for the next long quiet.
            state = .watching
            return .none
        default:
            return .none
        }
    }

    /// The user clicked "Keep recording". The caller hides the pop-up.
    public mutating func keep() {
        state = .kept
    }

    public var userChoseToKeep: Bool { state == .kept }
}

public enum StopReminderPreference {
    /// UserDefaults key for the reminder. On unless turned off: a forgotten
    /// recording fills the disk with silence and holds the microphone.
    public static let enabledKey = "stopReminderEnabled"

    public static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? true
    }
}
