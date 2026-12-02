// The app's shared state: the vault, the supervised backend, capture, and
// the library.

import AppKit
import Foundation
import MeetingNotesCore
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    @AppStorage("vaultPath") var vaultPath: String = ""

    @Published var library: [LibraryGroup] = []
    @Published var selectedMeetingID: String?
    @Published var lastRecordingMessage: String?
    /// Shown while the disk holding the vault is nearly full.
    @Published private(set) var lowDiskWarning: String?
    private var diskCheck: Task<Void, Never>?

    let client = BackendClient()
    let capture = CaptureController()
    let calendar = CalendarWatcher()
    let microphones = MicrophoneListModel()
    let libraryChat = LibraryChatModel()
    /// The floating "record this meeting?" pop-up, shown over whatever app is
    /// in front when a meeting is detected.
    private(set) lazy var meetingPrompt = MeetingPromptController(model: self)

    /// The meeting's title for a citation link, falling back to the id while
    /// the library list has not loaded it.
    func title(for meetingID: String) -> String {
        for group in library {
            if let meeting = group.meetings.first(where: { $0.id == meetingID }) {
                return meeting.title
            }
        }
        return meetingID
    }

    /// The title carried from an accepted calendar offer; the meeting can be
    /// renamed afterwards by clicking its title.
    var pendingTitle: String?
    private(set) var supervisor: BackendSupervisor?
    private(set) var coordinator: RecordingCoordinator?

    /// Attendees carried from an accepted calendar offer into the meeting
    /// that capture creates on Stop.
    var pendingAttendees: [MeetingAttendee] = []

    /// The placeholder meeting of the recording in progress, once the backend
    /// has made it: notes, links and screenshots go into it during the call,
    /// and Stop attaches the audio to it.
    @Published private(set) var recordingMeetingID: String?
    /// Changes with every start and stop, so a placeholder that arrives after
    /// its recording has ended is recognised and tidied away.
    private var recordingSession = UUID()

    /// The calendar meeting's end time carried from an accepted offer, for
    /// scheduling auto-stop.
    var pendingAutoStopEnd: Date?

    var vaultURL: URL? {
        vaultPath.isEmpty ? nil : URL(fileURLWithPath: vaultPath)
    }

    func openVault(at url: URL) {
        let defaultPrompt = Bundle.module.url(forResource: "Resources/summary_prompt", withExtension: "md")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        do {
            try VaultCreator.createOrOpen(at: url, defaultSummaryPrompt: defaultPrompt)
        } catch {
            lastRecordingMessage = "The vault could not be created: \(error.localizedDescription)"
            return
        }
        vaultPath = url.path
        bootBackend()
    }

    /// A second window (File > New Window, or one opened for an incoming
    /// link) calls this from its onAppear too. While a backend is running it
    /// is left alone: a second supervisor would kill it as an orphan, losing
    /// any job in flight. With none running (first run, before provisioning
    /// finished) it boots as before. `restart` is for setup finishing: the
    /// runtime was just replaced, so a backend still running the old code is
    /// stopped and a fresh one started.
    func bootBackend(restart: Bool = false) {
        guard let vaultURL else { return }
        if restart {
            supervisor?.stop()
        } else if let supervisor, supervisor.isProcessRunning {
            return
        }
        let coordinator = RecordingCoordinator(
            capturesDirectory: vaultURL.appendingPathComponent("captures"),
            backend: client,
            pending: FilePendingJobStore(
                fileURL: vaultURL.appendingPathComponent("settings/pending_recordings.json")))
        self.coordinator = coordinator

        let supervisor = BackendSupervisor(
            client: client, configPath: VaultCreator.configPath(for: vaultURL).path)
        self.supervisor = supervisor
        supervisor.start()

        // The backend is a child of this app and stops with it.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak supervisor] _ in
            MainActor.assumeIsolated { supervisor?.stop() }
        }

        Task {
            // Give the backend a moment, then load the library and enqueue
            // anything captured while it was down.
            for _ in 0..<20 {
                try? await Task.sleep(for: .seconds(1))
                if case .running = supervisor.state {
                    coordinator.flushPending()
                    // A placeholder left "recording" by a crash or force quit
                    // is settled: kept for its notes, or removed if empty.
                    if !capture.isCapturing {
                        try? await client.settleStaleRecordings(keep: coordinator.pendingMeetingIDs())
                    }
                    await refreshLibrary()
                    break
                }
            }
        }
        // A disk that fills during a call loses the meeting, so free space
        // is watched and warned about well before then.
        diskCheck?.cancel()
        diskCheck = Task { [weak self] in
            while !Task.isCancelled {
                self?.checkDiskSpace()
                try? await Task.sleep(for: .seconds(300))
            }
        }
        calendar.isRecording = { [weak self] in self?.capture.isCapturing ?? false }
        calendar.start()
        meetingPrompt.start()

        // Processing happens in the background, so the library keeps itself
        // fresh rather than showing stale statuses until the next click.
        libraryPoll?.cancel()
        libraryPoll = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                await refreshLibrary()
            }
        }
    }

    private var libraryPoll: Task<Void, Never>?

    /// Polled every few seconds so processing progress shows on its own.
    /// Only a changed library is published: every publish re-renders each view
    /// that observes the model (the whole window), and an unconditional one
    /// every three seconds kept the main thread busy most of the time while
    /// the app sat idle, growing costlier the longer it ran.
    func refreshLibrary() async {
        guard let fresh = try? await client.library(), fresh != library else { return }
        library = fresh
    }

    // MARK: - Import

    /// Import one or more existing files as meetings: audio through the
    /// recording pipeline, written transcripts straight to the index and
    /// summary. Progress is reported in the status banner.
    func importFiles(_ urls: [URL]) {
        let selection = ImportSelection.from(urls: urls)
        guard !selection.isEmpty else { return }
        // Acknowledge at once: the backend converts audio before it answers
        // (about 1.5 s per hour of compressed audio), so without this the
        // drop looked ignored until the file was in.
        lastRecordingMessage = selection.count == 1
            ? "Importing \((selection.audio.first ?? selection.transcripts.first)!.lastPathComponent)…"
            : "Importing \(selection.count) files…"
        Task {
            var imported = 0
            var lastError: String?
            for url in selection.audio {
                do {
                    _ = try await client.importAudioFile(path: url.path, title: Self.title(for: url))
                    imported += 1
                } catch {
                    lastError = "Could not import \(url.lastPathComponent): \(error.localizedDescription)"
                }
            }
            for url in selection.transcripts {
                do {
                    // No title: the backend reads the transcript's own front
                    // matter or heading first, and falls back to the filename.
                    _ = try await client.importTranscriptFile(path: url.path, title: nil)
                    imported += 1
                } catch {
                    lastError = "Could not import \(url.lastPathComponent): \(error.localizedDescription)"
                }
            }
            if imported > 0 {
                await refreshLibrary()
                lastRecordingMessage = Self.importMessage(selection, imported: imported)
            } else if let lastError {
                lastRecordingMessage = lastError
            }
        }
    }

    static func title(for url: URL) -> String {
        url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
    }

    private static func importMessage(_ selection: ImportSelection, imported: Int) -> String {
        if imported == 1, selection.count == 1 {
            let name = (selection.audio.first ?? selection.transcripts.first)!.lastPathComponent
            return selection.audio.isEmpty
                ? "Imported \(name). It will summarise now."
                : "Imported \(name). It will transcribe and summarise now."
        }
        return "Imported \(imported) meetings. They will process now."
    }

    // MARK: - Meeting offers

    /// Start recording from a detected meeting, from the pop-up or the strip
    /// in the window alike.
    ///
    /// A calendar offer names the meeting and schedules auto-stop from the
    /// event. A call offer deliberately does not: startRecording then borrows
    /// whichever calendar event is happening now, so a Teams call joined late
    /// is still titled, attended, and auto-stopped from its invite.
    func acceptOffer(_ offer: CalendarWatcher.Offer) {
        if offer.fromCalendar {
            pendingTitle = offer.title
            pendingAttendees = offer.attendees.map {
                MeetingAttendee(name: $0.name, email: $0.email)
            }
            pendingAutoStopEnd = offer.end
        }
        calendar.accepted()
        startRecording(microphone: microphones.selection)
    }

    // MARK: - Recording

    /// Guards start/stop so a rapid double press (button plus hotkey, or a
    /// hotkey repeat) cannot start or stop twice and crash the audio engine.
    private var isTransitioning = false

    func checkDiskSpace() {
        guard let vaultURL, let free = DiskSpace.freeBytes(at: vaultURL) else { return }
        lowDiskWarning = DiskSpace.warning(freeBytes: free)
    }

    func startRecording(microphone: InputDevice?) {
        guard let coordinator, !capture.isCapturing, !isTransitioning else { return }
        isTransitioning = true
        // Warn, never block: missing the call would be worse.
        checkDiskSpace()
        // If this recording was not started from an accepted calendar offer,
        // borrow the title, attendees, and end time from a meeting happening
        // right now, so hand-started recordings are named and auto-stop too.
        var autoStopEnd = pendingAutoStopEnd
        if pendingTitle == nil, let current = calendar.currentEvent() {
            pendingTitle = current.title
            pendingAttendees = current.attendees.map { MeetingAttendee(name: $0.name, email: $0.email) }
            autoStopEnd = current.end
        }
        Task {
            defer { isTransitioning = false }
            // Ask for the microphone up front, so the consent prompt appears
            // the first time rather than the engine quietly running silent.
            let granted = await CaptureController.requestMicrophoneAccess()
            let readiness = CaptureReadiness.evaluate(
                microphone: granted ? .granted : .denied,
                systemAudio: .granted)  // no public query; the tap itself reports failure
            if case .blocked(let message) = readiness {
                lastRecordingMessage = message
                return
            }
            do {
                // Capture must come up before the coordinator is marked
                // recording, so a tap failure leaves no meeting behind.
                try await capture.start(microphoneDeviceID: microphone.flatMap(\.captureDeviceID))
                coordinator.start()
                scheduleAutoStop(meetingEnd: autoStopEnd)
                pendingAutoStopEnd = nil
                lastRecordingMessage = nil
                let session = UUID()
                recordingSession = session
                recordingMeetingID = nil
                let title = pendingTitle ?? "Meeting"
                let attendees = pendingAttendees
                // Not awaited: recording never waits on the backend.
                Task { await openPlaceholder(title: title, attendees: attendees, session: session) }
            } catch {
                coordinator.cancel()
                lastRecordingMessage = "Recording could not start: \(error.localizedDescription)"
            }
        }
    }

    /// Create the recording's meeting and open it, so notes, links and
    /// screenshots can be added during the call. With the backend down the
    /// recording carries on and its meeting is made on Stop, as before.
    private func openPlaceholder(title: String, attendees: [MeetingAttendee], session: UUID) async {
        guard let id = try? await client.beginRecording(title: title) else { return }
        guard recordingSession == session, capture.isCapturing else {
            // Stopped before the placeholder arrived; the audio went to a
            // meeting of its own, so this empty one is removed.
            try? await client.settleRecording(id)
            return
        }
        recordingMeetingID = id
        if !attendees.isEmpty {
            try? await client.setAttendees(id, attendees: attendees)
        }
        selectedMeetingID = id
        await refreshLibrary()
    }

    // MARK: - Auto-stop and the stop reminder

    /// Watch a running recording for the end of the meeting. When the call
    /// ended, the calendar meeting is over, or the recording has been silent,
    /// each for five minutes, a pop-up asks whether to stop (StopReminder);
    /// the recording stops only on that click. A calendar meeting past its
    /// scheduled end still stops on its own (AutoStop), but only after a
    /// longer quiet, so the pop-up comes first, and never after the user
    /// chose "Keep recording". The maximum length is a hard cap for every
    /// recording. A timer re-checks often rather than sleeping to a fixed
    /// deadline, so an overrunning meeting is recorded in full.
    private var autoStopTask: Task<Void, Never>?
    private var stopReminder = StopReminder()
    /// How long the recording must be quiet, past a calendar meeting's end,
    /// before it stops without an answer to the pop-up: the reminder's five
    /// minutes plus ten more.
    private static let quietThreshold: TimeInterval = StopReminder.remindAfter + 10 * 60
    private static let watchInterval: Duration = .seconds(15)

    private func scheduleAutoStop(meetingEnd: Date?) {
        autoStopTask?.cancel()
        stopReminder = StopReminder()
        let maxMinutes = UserDefaults.standard.object(forKey: "maxRecordingMinutes") as? Int ?? 180
        let maxStopAt = Date().addingTimeInterval(Double(maxMinutes) * 60)
        let windDownAt = meetingEnd ?? .distantFuture
        autoStopTask = Task { [weak self] in
            // When a call app last held the microphone during this recording.
            var callLastSeen: Date?
            while true {
                try? await Task.sleep(for: Self.watchInterval)
                guard let self, !Task.isCancelled, self.capture.isCapturing else { return }
                let now = Date()
                let quiet = self.capture.secondsQuiet()
                let callActive = !MeetingDetection.callAppsCapturing(
                    bundleIDs: MicrophoneActivity.processesCapturingInput()).isEmpty
                if callActive { callLastSeen = now }
                let signals = StopReminder.Signals(
                    quietSeconds: quiet,
                    callActive: callActive,
                    secondsSinceCallEnded: callActive
                        ? nil : callLastSeen.map { now.timeIntervalSince($0) },
                    secondsPastScheduledEnd: now > windDownAt
                        ? now.timeIntervalSince(windDownAt) : nil)
                self.updateStopReminder(signals, now: now)
                let decision = AutoStop.decide(
                    now: now, windDownAt: windDownAt, maxStopAt: maxStopAt,
                    secondsQuiet: quiet, quietThreshold: Self.quietThreshold,
                    userChoseToKeep: self.stopReminder.userChoseToKeep)
                if case .stop(let reason) = decision {
                    self.meetingPrompt.hideStopReminder()
                    self.lastRecordingMessage = "Recording stopped automatically because \(reason)."
                    self.stopRecording()
                    return
                }
            }
        }
    }

    private func updateStopReminder(_ signals: StopReminder.Signals, now: Date) {
        guard StopReminderPreference.isEnabled() else {
            meetingPrompt.hideStopReminder()
            return
        }
        switch stopReminder.update(signals, now: now) {
        case .show(let reason):
            meetingPrompt.showStopReminder(
                title: pendingTitle ?? "Meeting",
                reason: reason,
                onStop: { [weak self] in
                    self?.meetingPrompt.hideStopReminder()
                    self?.stopRecording()
                },
                onKeep: { [weak self] in
                    self?.stopReminder.keep(now: Date())
                    self?.meetingPrompt.hideStopReminder()
                })
        case .hide:
            meetingPrompt.hideStopReminder()
        case .none:
            break
        }
    }

    /// Start or stop, whichever is not current. Driven by the global hotkey,
    /// so pressing it again stops the recording.
    func toggleRecording() {
        guard coordinator != nil, !isTransitioning else { return }
        if capture.isCapturing {
            stopRecording()
        } else {
            startRecording(microphone: microphones.selection)
        }
    }

    func stopRecording() {
        guard let coordinator, capture.isCapturing, !isTransitioning else { return }
        isTransitioning = true
        autoStopTask?.cancel()
        meetingPrompt.hideStopReminder()
        Task {
            defer { isTransitioning = false }
            let result = await capture.stop()
            let title = pendingTitle ?? "Meeting"
            pendingTitle = nil
            let placeholderID = recordingMeetingID
            recordingMeetingID = nil
            recordingSession = UUID()
            do {
                let outcome = try coordinator.stop(result, title: title, meetingID: placeholderID)
                switch outcome {
                case .enqueued(let meetingID):
                    lastRecordingMessage = "Saved and queued for processing. You can start the next meeting now."
                    if !pendingAttendees.isEmpty {
                        let attendees = pendingAttendees
                        try? await client.setAttendees(meetingID, attendees: attendees)
                    }
                case .pendingBackend:
                    lastRecordingMessage = "Saved. The backend is not running yet, so processing will start when it is."
                case .emptyRecording:
                    if let placeholderID {
                        try? await client.settleRecording(placeholderID)
                        lastRecordingMessage = "That recording captured no audio. Any notes you "
                            + "wrote are kept. Check the microphone and system-audio permissions."
                    } else {
                        lastRecordingMessage = "That recording captured no audio, so nothing was saved. "
                            + "Check the microphone and system-audio permissions and the input levels."
                    }
                }
                pendingAttendees = []
            } catch {
                if let placeholderID {
                    try? await client.settleRecording(placeholderID)
                }
                lastRecordingMessage = "The recording could not be saved: \(error.localizedDescription)"
            }
            await refreshLibrary()
        }
    }

    // MARK: - Shortcuts into the vault

    // MARK: - Links from other apps

    /// `polenta://note/<meeting_id>` selects that meeting. A link that is not
    /// a meeting, or names a meeting this vault does not have, leaves the
    /// window as it was and says so in the status line for a few seconds.
    /// Other schemes and hosts are ignored.
    func openNoteLink(_ url: URL) {
        let link = NoteLink.parse(url)
        switch link {
        case .ignored:
            return
        case .malformed:
            NSApp.activate(ignoringOtherApps: true)
            showNotice(NoteLink.notice(for: link))
        case .note(let id):
            NSApp.activate(ignoringOtherApps: true)
            guard let vaultURL else {
                showNotice("Choose a vault first, then open the link again.")
                return
            }
            guard NoteLink.meetingFolder(id: id, vault: vaultURL) != nil else {
                showNotice(NoteLink.notice(forUnknownID: id))
                return
            }
            selectedMeetingID = id
            // A meeting the library has not listed yet (the app may have just
            // launched) appears once the backend answers.
            Task { await refreshLibrary() }
        }
    }

    /// Puts the meeting's polenta://note link on the clipboard, as plain text
    /// and as a URL, so it pastes as a link where the target app supports one.
    func copyNoteLink(meetingID: String) {
        guard let url = NoteLink.url(forMeetingID: meetingID) else {
            showNotice("This meeting has no link to copy.")
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.declareTypes([.URL, .string], owner: nil)
        (url as NSURL).write(to: pasteboard)
        pasteboard.setString(url.absoluteString, forType: .string)
        showNotice("Link copied.", for: 3)
    }

    /// A status-line message that clears itself unless something else has
    /// replaced it meanwhile.
    private func showNotice(_ text: String?, for seconds: Double = 8) {
        guard let text else { return }
        lastRecordingMessage = text
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, self.lastRecordingMessage == text else { return }
            self.lastRecordingMessage = nil
        }
    }

    func revealInFinder(path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func revealLogs() {
        guard let vaultURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting(
            [vaultURL.appendingPathComponent("logs")])
    }

    func editSummaryPrompt() {
        guard let vaultURL else { return }
        NSWorkspace.shared.open(VaultCreator.summaryPromptPath(for: vaultURL))
    }
}
