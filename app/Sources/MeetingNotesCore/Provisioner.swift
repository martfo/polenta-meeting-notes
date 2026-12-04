// Backend provisioning at first run. The shipped app needs no Python or uv
// on the machine: on first launch it provisions the backend into Application
// Support, once per Mac, with a progress view rather than a terminal. The
// installer steps are injected so tests drive every outcome without a
// network or a real toolchain.

import Foundation

public enum RuntimeLocation {
    /// ~/Library/Application Support/MeetingNotes
    public static func applicationSupport() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("MeetingNotes")
    }

    /// The provisioned environment, kept separate from the vault the user
    /// chooses.
    public static func runtimeDirectory(under support: URL? = nil) -> URL {
        (support ?? applicationSupport()).appendingPathComponent("runtime")
    }

    public static func markerFile(runtime: URL) -> URL {
        runtime.appendingPathComponent(".provisioned")
    }
}

/// The marker's content; bump to force re-provisioning after a breaking
/// runtime change. Re-provisioning over a complete runtime is quick: the
/// Python build and the dependencies are already in place, so only the
/// backend package reinstalls.
/// 2: the backend is installed with the pipeline and embeddings extras, so
///    transcription and library search work in the installed app.
/// 3: backend fixes: the bge-m3 repo id resolves, and the backend exits with
///    its parent app instead of lingering as an orphan.
/// 4: naming a speaker refreshes transcript.md and meeting.md.
/// 5: meetings can be renamed, and naming a speaker regenerates the summary
///    from the resolved transcript.
/// 6: the meeting detail carries its folder name for the filing menu.
/// 7: attendee pre-fill from calendar invites.
/// 8: naming a speaker re-embeds the search index, not just the summary, so
///    library chat knows the resolved names.
/// 9: editable summaries with in-place name patching, and multi-turn chat.
/// 10: library chat cites only the meetings the answer drew on.
/// 11: notes changes regenerate machine summaries and ask before touching
///     edited ones.
/// 12: meetings can be deleted, and call detection triggers on changes only.
/// 13: empty recordings are rejected and old empty-recording meetings are
///     purged at startup.
/// 14: pasted-image text is OCR'd at paste time and reaches chat and search.
/// 15: a folder-scoped library search that finds nothing widens to the vault.
/// 16: refiling a meeting moves its chunks in the search index too.
/// 17: the model's Sources trailer is always stripped from library answers.
/// 18: library chat prompt hardened against false negatives; wider retrieval.
/// 19: import meetings from a Granola CSV export.
/// 20: Granola-style bulleted summary prompt with a Decisions section; the
///     import reconciles every CSV row.
/// 21: endpoint to restore the bundled default summary prompt into a vault.
/// 22: silent recordings skip transcription and get a plain no-speech note
///     instead of a fabricated summary.
/// 23: summary prompt variables ({{meeting_datetime}}), folder suggestions use
///     the summary, and the library listing carries the full start time.
/// 24: dual-channel capture and pipeline (mic vs system transcribed
///     separately, remote-only diarisation), owner name, channel normalisation.
/// 25: audio is decoded for transcription and diarisation with the standard
///     library instead of WhisperX's ffmpeg shell-out, so the shipped app
///     needs no manual ffmpeg install; Whisper is fed an initial prompt of the
///     meeting's participant names and the configured glossary; folder
///     suggestions learn from the titles already filed in each folder; and the
///     summary prompt no longer attributes points to placeholder labels.
/// 26: per-channel normalisation targets speech loudness (voiced RMS) with a
///     limiter instead of scaling by peak, so the quiet remote channel is
///     actually lifted above the transcriber's voice-activity threshold.
/// 27: reprocessing a meeting replaces its speaker assignments instead of
///     failing their UNIQUE constraint, so Retry can re-run a ready meeting
///     end to end (needed to reprocess repaired audio).
/// 28: the Granola import maps the real export's columns (document_created,
///     workspace_name) and lands the user's typed notes column in notes.md,
///     kept separate from the AI summary.
/// 29: transcription uses distil-large-v3 instead of large-v3 (~2x faster on
///     CPU, English only); the new model downloads once on next online use.
/// 30: the PyTorch pipeline stages (pyannote diarisation and embedding,
///     wav2vec2 alignment) run on the Apple GPU via Metal (MPS) where
///     available, with a CPU fallback; diarisation is ~20x faster.
/// 31: that GPU path now recovers from a runtime failure (a meta-tensor move
///     error seen on a real run): alignment, diarisation, and embedding each
///     retry on CPU if a GPU op fails, so a device quirk slows a meeting
///     rather than failing it.
/// 32: the folder suggestion is computed once and cached on the meeting row
///     (precomputed after summarising), so opening a meeting no longer re-runs
///     the slow LLM call every time.
/// 33: summaries left pending because LM Studio was down now resume on their
///     own: the worker re-enqueues them when it is idle and LM Studio is
///     reachable again, making the "retried later" promise real.
/// 34: importing an audio file (mp3, m4a, a WAV at another rate) converts it to
///     the vault's 16 kHz mono format on the way in, so an existing recording
///     is transcribed, diarised, and summarised like a live meeting.
/// 35: an imported file named for when it was recorded (a date/time in the
///     filename) is filed under that date rather than the moment of import.
/// 36: a meeting's recorded date can be adjusted after the fact (the started_at
///     column and meeting.md front matter update; the id stays), so an import
///     filed on the wrong day can be corrected.
/// 37: transcription uses more CPU threads (~2x faster on a many-core Mac), and
///     folder suggestions never invent a generic catch-all folder (General,
///     Uncategorized, ...) and prefer an existing folder.
/// 38: a written transcript can be imported: drag a markdown or text file onto
///     the window (or Settings, Import) and its turns are read into a meeting
///     with no audio, then indexed and summarised like a recording.
/// 39: library search finds what was actually said. Passages are runs of turns
///     (about 150 words, speakers inline) instead of one per turn; summaries and
///     notes are searchable; keyword matches are fused with meaning-based search;
///     the best hits are widened with what was said around them; and the answer
///     prompt no longer links unrelated passages or reports examples as events.
///     An existing vault's index is rebuilt in the background on first start.
/// 40: the answer prompt's example and code comments use invented examples
///     only; no behaviour change.
/// 41: a recording's meeting is created when recording starts (status
///     "recording"), so notes, links and screenshots can be added during the
///     call; Stop attaches the audio to it, and a recording that captured
///     nothing keeps the meeting only if it has notes.
/// 42: library storage. A recording's raw capture is removed once its meeting
///     holds an identical copy (and the old duplicates are swept at start);
///     the Storage section reports sizes and growth; an optional retention
///     setting deletes or moves recordings past a chosen age (default:
///     forever); a retry that would need a removed recording is refused.
/// 43: a pasted image can be stored without the backend appending its link to
///     notes.md, so the app shows it inline where it was pasted.
/// 44: saving notes whose only change is an image's display width (kept in
///     its alt text, Obsidian style: ![pasted image|320](assets/x.png)) leaves
///     the summary and search index alone.
/// 45: LM Studio set to require authentication: the backend sends its API
///     token (kept in the Keychain, set in Settings) as a bearer token, and
///     /health reports "token_rejected" when it is missing or wrong.
/// 46: with two or more models loaded LM Studio refuses a chat that names
///     none, so each chat names a loaded chat model (or lmstudio_model from
///     config.json); any other refusal carries LM Studio's own reason.
/// 47: chats are streamed, so a slow model's long summary is not cut off at
///     the 10-minute timeout and re-queued for ever; a real stall fails the
///     stage with a reason. The model is chosen in Settings.
/// 48: a vault shared by two Macs. The backend scans the vault for meetings
///     the other Mac added, changed or deleted (at start, every 2 minutes
///     while idle, and on request), new folder names carry a short Mac name,
///     and the start-up purge never removes an imported meeting.
public let runtimeVersion = "48"

public protocol RuntimeInstalling {
    /// Fetch the standalone CPython build for Apple Silicon.
    func fetchPython(into runtime: URL) throws
    /// Create the environment with uv.
    func createEnvironment(at runtime: URL) throws
    /// Install the pinned dependencies.
    func installDependencies(at runtime: URL) throws
    /// Start the backend once and check its health endpoint answers.
    func verifyBackendStarts(at runtime: URL) throws
}

public final class Provisioner {
    public enum State: Equatable {
        case notStarted
        case inProgress(step: String)
        case ready
        /// A plain message and a retryable state, never a half-built one
        /// treated as done.
        case failed(String)
    }

    public private(set) var state: State = .notStarted
    /// Observed by the progress view.
    public var onStep: ((String) -> Void)?

    private let runtime: URL
    private let installer: RuntimeInstalling

    public init(runtime: URL, installer: RuntimeInstalling) {
        self.runtime = runtime
        self.installer = installer
    }

    /// True when the runtime is absent or incomplete; false when present and
    /// valid. A directory without a valid marker is a partial install.
    public static func isFirstRun(runtime: URL) -> Bool {
        let marker = RuntimeLocation.markerFile(runtime: runtime)
        guard let content = try? String(contentsOf: marker, encoding: .utf8) else { return true }
        return content.trimmingCharacters(in: .whitespacesAndNewlines) != runtimeVersion
    }

    /// Runs every step in order. Steps are written to be idempotent, so a
    /// previous partial attempt is simply run over: provisioning resumes
    /// rather than failing. Only a complete run writes the marker.
    @discardableResult
    public func provision() -> State {
        let steps: [(String, (URL) throws -> Void)] = [
            ("Fetching Python", installer.fetchPython(into:)),
            ("Creating the environment", installer.createEnvironment(at:)),
            ("Installing the backend", installer.installDependencies(at:)),
            ("Checking the backend starts", installer.verifyBackendStarts(at:)),
        ]
        do {
            try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: true)
            for (name, step) in steps {
                state = .inProgress(step: name)
                onStep?(name)
                try step(runtime)
            }
            try runtimeVersion.write(
                to: RuntimeLocation.markerFile(runtime: runtime), atomically: true, encoding: .utf8)
            state = .ready
        } catch {
            state = .failed(
                "Setting up the backend did not finish: \(error.localizedDescription) "
                + "Check the network is available and press Retry.")
        }
        return state
    }
}
