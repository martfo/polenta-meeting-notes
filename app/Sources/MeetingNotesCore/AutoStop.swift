// When to stop a recording on its own. A calendar meeting's scheduled end is
// no longer a hard cutoff: past it, recording continues while the meeting is
// still audible and only stops once the audio has gone quiet (the meeting
// really ended) or the maximum length is reached. "Quiet" means the microphone
// and the call audio both, so an in-person meeting that overruns is not cut
// off because its call channel was silent all along. The quiet before a stop
// is longer than the StopReminder's, so the user is asked first. Pure logic, decided on a timer tick, so it
// is tested without real audio.

import Foundation

public enum AutoStopDecision: Equatable {
    case keepRecording
    case stop(reason: String)
}

public enum AutoStop {
    /// Decide, at `now`, whether the recording should stop.
    ///
    /// - `windDownAt`: the scheduled end (use `.distantFuture` when the
    ///   recording is not tied to a calendar meeting, so only the cap applies).
    ///   Before it, the recording never stops for quiet, so an early lull in a
    ///   meeting that is still going does not end it.
    /// - `maxStopAt`: the hard cap, a safety net for a forgotten recording.
    /// - `secondsQuiet`: how long the microphone and the call audio have both
    ///   been silent.
    /// - `quietThreshold`: how long that silence must last, past the scheduled
    ///   end, before the meeting is judged over.
    /// - `userChoseToKeep`: the user answered the stop reminder with "Keep
    ///   recording", so quiet alone does not stop it (the cap still does).
    public static func decide(
        now: Date,
        windDownAt: Date,
        maxStopAt: Date,
        secondsQuiet: TimeInterval,
        quietThreshold: TimeInterval,
        userChoseToKeep: Bool = false
    ) -> AutoStopDecision {
        if now >= maxStopAt {
            return .stop(reason: "the maximum recording length was reached")
        }
        if now >= windDownAt, !userChoseToKeep, secondsQuiet >= quietThreshold {
            return .stop(reason: "the meeting ended")
        }
        return .keepRecording
    }
}
