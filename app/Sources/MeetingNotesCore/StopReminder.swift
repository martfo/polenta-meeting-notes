// The "has the meeting ended?" reminder. A recording left running after a
// call or a meeting ends goes on until someone stops it, so a pop-up asks
// whether to stop. The recording never stops on the pop-up alone: the user
// clicks Stop, or (for a calendar meeting past its end) AutoStop stops it
// later if the pop-up is left unanswered. Pure logic, driven by a timer tick,
// so it is tested without real audio or real calls.
//
// Silence alone was not enough. After a call, people talk in the room, type,
// or play music, so the recording almost never hears five quiet minutes (a
// long recording can go an hour with no quiet run longer than half a
// minute). So the pop-up has three reasons, any one of which is enough:
//   - the call ended: a call app held the microphone during this recording,
//     and no call app has held it for five minutes;
//   - the calendar meeting is over: five minutes past its scheduled end, with
//     no call app on the microphone (a call that overruns does not count);
//   - silence: five minutes in which both the microphone and the call audio
//     heard nothing, for a meeting in a room with no call and no calendar.

import Foundation

public struct StopReminder: Equatable {
    public enum Action: Equatable {
        case none
        case show(Reason)
        case hide
    }

    public enum Reason: Equatable {
        case callEnded
        case meetingOver
        case silence
    }

    /// What the timer measured on one tick.
    public struct Signals: Equatable {
        /// How long both channels have been quiet.
        public var quietSeconds: TimeInterval
        /// Whether a call app holds the microphone now.
        public var callActive: Bool
        /// How long since a call app last held the microphone, when one held
        /// it during this recording and none holds it now; nil otherwise.
        public var secondsSinceCallEnded: TimeInterval?
        /// How far past the calendar meeting's scheduled end; nil without a
        /// calendar meeting or before its end.
        public var secondsPastScheduledEnd: TimeInterval?

        public init(quietSeconds: TimeInterval, callActive: Bool = false,
                    secondsSinceCallEnded: TimeInterval? = nil,
                    secondsPastScheduledEnd: TimeInterval? = nil) {
            self.quietSeconds = quietSeconds
            self.callActive = callActive
            self.secondsSinceCallEnded = secondsSinceCallEnded
            self.secondsPastScheduledEnd = secondsPastScheduledEnd
        }
    }

    public enum State: Equatable {
        /// Recording, and the meeting looks live: waiting for it to end.
        case watching
        /// The pop-up is up.
        case showing
        /// The user chose to keep recording, at this time. No new pop-up
        /// until the meeting looks live again, or until askAgainAfter.
        case kept(since: Date)
    }

    /// How long a call must be over, a meeting past its end, or the
    /// recording silent, before the pop-up.
    public static let remindAfter: TimeInterval = 5 * 60
    /// After "Keep recording", how long before asking again while the
    /// meeting still looks over.
    public static let askAgainAfter: TimeInterval = 30 * 60

    public private(set) var state: State = .watching

    public init() {}

    /// Why the meeting looks over, or nil while it looks live. The call
    /// ending comes first: it is the surest sign and the clearest message.
    public static func reason(
        for signals: Signals, after limit: TimeInterval = remindAfter
    ) -> Reason? {
        if let since = signals.secondsSinceCallEnded, since >= limit {
            return .callEnded
        }
        if let past = signals.secondsPastScheduledEnd, past >= limit, !signals.callActive {
            return .meetingOver
        }
        if signals.quietSeconds >= limit {
            return .silence
        }
        return nil
    }

    /// Called on every tick.
    public mutating func update(
        _ signals: Signals, now: Date = Date(), remindAfter: TimeInterval = Self.remindAfter
    ) -> Action {
        let reason = Self.reason(for: signals, after: remindAfter)
        switch state {
        case .watching:
            guard let reason else { return .none }
            state = .showing
            return .show(reason)
        case .showing:
            guard reason == nil else { return .none }
            // The meeting looks live again (a new call, or sound after a
            // silence): the question no longer applies.
            state = .watching
            return .hide
        case .kept(let since):
            guard let reason else {
                // Live again after "keep": watch for the next end.
                state = .watching
                return .none
            }
            guard now.timeIntervalSince(since) >= Self.askAgainAfter else { return .none }
            state = .showing
            return .show(reason)
        }
    }

    /// The user clicked "Keep recording". The caller hides the pop-up.
    public mutating func keep(now: Date = Date()) {
        state = .kept(since: now)
    }

    public var userChoseToKeep: Bool {
        if case .kept = state { return true }
        return false
    }
}

public enum StopReminderPreference {
    /// UserDefaults key for the reminder. On unless turned off: a forgotten
    /// recording fills the disk and holds the microphone.
    public static let enabledKey = "stopReminderEnabled"

    public static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? true
    }
}
