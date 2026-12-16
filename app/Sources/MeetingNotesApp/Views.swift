// The window: library on the left, meeting detail on the right, the
// recording bar along the bottom, and plain status lines when the backend or
// LM Studio needs attention. No silent failures.

import MeetingNotesCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct MeetingNotesApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .frame(minWidth: 980, minHeight: 640)
                .onAppear {
                    // While setup is due the runtime is about to be replaced, so
                    // no backend starts from it; setup boots one when it is done.
                    if model.vaultURL != nil, !RootView.firstRunNeeded() { model.bootBackend() }
                    // The global hotkey toggles recording even when another
                    // app has focus.
                    GlobalHotKey.shared.action = { [weak model] in model?.toggleRecording() }
                    GlobalHotKey.shared.applyFromDefaults()
                }
                // polenta://note/<meeting_id>, from the task manager's action
                // items. Launches or foregrounds the app on that meeting.
                .onOpenURL { url in model.openNoteLink(url) }
                // Route every link to the window already open. Without this,
                // SwiftUI opens a new window per link (and each new window's
                // onAppear rebooted the backend). With no window open, SwiftUI
                // still makes one.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @State private var needsFirstRun = RootView.firstRunNeeded()
    @AppStorage(Appearance.sizeKey) private var baseFontSize = Appearance.defaultSize
    @AppStorage(Appearance.designKey) private var fontDesign = "system"

    /// First run is decided by the provisioning marker and its version, not
    /// by whether some runtime happens to exist: an outdated runtime must be
    /// provisioned over, not reused.
    static func firstRunNeeded() -> Bool {
        if ProcessInfo.processInfo.environment["MEETINGNOTES_BACKEND_PYTHON"] != nil {
            return false  // a development checkout supplies its own backend
        }
        return Provisioner.isFirstRun(runtime: RuntimeLocation.runtimeDirectory())
    }

    var body: some View {
        Group {
            if model.vaultURL == nil {
                VaultPicker()
            } else if needsFirstRun {
                FirstRunView {
                    needsFirstRun = false
                    model.bootBackend(restart: true)
                }
            } else {
                MainSplit()
            }
        }
        .font(Appearance.font(size: baseFontSize, design: fontDesign))
    }
}

struct VaultPicker: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 16) {
            Text("Choose where your meeting vault lives")
                .font(.title2)
            Text("Everything the app stores, meetings, transcripts, summaries, "
                 + "and notes, goes into this one folder. Pick an existing vault "
                 + "to open it as it is.")
                .frame(maxWidth: 460)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Choose a folder") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.canCreateDirectories = true
                panel.prompt = "Use this folder"
                if panel.runModal() == .OK, let url = panel.url {
                    model.openVault(at: url)
                }
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(40)
    }
}

struct MainSplit: View {
    @EnvironmentObject var model: AppModel
    @State private var showLibraryChat = false
    // Files dropped on the window, held until the user confirms the import.
    @State private var dropped = ImportSelection()
    @State private var confirmingImport = false
    @State private var dropTargeted = false

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                StatusBanner()
                NavigationSplitView {
                    LibraryList()
                } detail: {
                    if let meetingID = model.selectedMeetingID {
                        MeetingDetailScreen(meetingID: meetingID)
                            .id(meetingID)
                    } else {
                        Text("Choose a meeting, or press Start to record one.")
                            .foregroundStyle(.secondary)
                    }
                }
                Divider()
                RecordingBar(capture: model.capture, calendar: model.calendar,
                             microphones: model.microphones)
            }

            // The library chat fills the whole app area, so leaving it to read
            // a cited meeting and returning keeps the conversation.
            if showLibraryChat {
                LibraryChatPanel(
                    chat: model.libraryChat,
                    onOpenMeeting: { meetingID in
                        model.selectedMeetingID = meetingID
                        showLibraryChat = false
                    },
                    onClose: { showLibraryChat = false })
                    .environmentObject(model)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: showLibraryChat)
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            collectDrops(providers)
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .confirmationDialog(dropped.prompt(), isPresented: $confirmingImport,
                            titleVisibility: .visible) {
            Button("Import") {
                model.importFiles(dropped.audio + dropped.transcripts)
                dropped = ImportSelection()
            }
            Button("Cancel", role: .cancel) { dropped = ImportSelection() }
        }
        .navigationTitle("Polenta Meeting Notes")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 22, height: 22)
                    .padding(.trailing, 2)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Ask the library") { showLibraryChat.toggle() }
                RecordToolbarButton(capture: model.capture)
            }
        }
    }

    /// Gather the importable files from a drop, then ask to confirm. Returns
    /// whether the drop held anything importable, so a drop of something else
    /// (a PDF, a folder) is declined rather than silently swallowed.
    private func collectDrops(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        }
        guard !fileProviders.isEmpty else { return false }
        let collected = NSMutableArray()
        let lock = NSLock()
        let group = DispatchGroup()
        for provider in fileProviders {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url, ImportKind.of(url: url) != nil {
                    lock.lock(); collected.add(url); lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let selection = ImportSelection.from(urls: collected.compactMap { $0 as? URL })
            if !selection.isEmpty {
                dropped = selection
                confirmingImport = true
            }
        }
        return true
    }
}

struct RecordToolbarButton: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var capture: CaptureController
    // The keys are read so the tooltip updates when the shortcut changes.
    @AppStorage(RecordShortcut.key) private var shortcutKey = RecordShortcut.defaultKey
    @AppStorage(RecordShortcut.modifiersKey) private var modifierRaw = RecordShortcut.defaultModifiers.rawValue

    var body: some View {
        if capture.isCapturing {
            Button {
                model.stopRecording()
            } label: {
                Label("Stop recording", systemImage: "stop.fill")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(PillButtonStyle(background: .red, foreground: .white))
            .help("Stop recording (\(RecordShortcut.displayString()))")
        } else {
            Button {
                model.startRecording(microphone: model.microphones.selection)
            } label: {
                Label("Start recording", systemImage: "record.circle")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(PillButtonStyle(background: Color(white: 0.96), foreground: .black))
            .help("Start recording (\(RecordShortcut.displayString()))")
        }
    }
}

/// A text input with a fill slightly lighter than its surround and a soft
/// border, so the box stays visible against the dark background rather than
/// melting into it.
struct SoftFieldBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.07))
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.12)))
    }
}

extension View {
    func softField() -> some View { modifier(SoftFieldBackground()) }
}

/// A rounded, filled pill: a light background with dark text stands out in the
/// toolbar, as the record control should.
struct PillButtonStyle: ButtonStyle {
    var background: Color
    var foreground: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(background.opacity(configuration.isPressed ? 0.8 : 1.0))
            .clipShape(Capsule())
            .contentShape(Capsule())
    }
}

struct SettingsSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Appearance.sizeKey) private var baseFontSize = Appearance.defaultSize
    @AppStorage(Appearance.designKey) private var fontDesign = "system"
    @State private var importStatus: String?
    @State private var importing = false
    @State private var promptRestored = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Import") {
                    LabeledContent {
                        Button(importing ? "Importing…" : "Choose audio…") { chooseAudioFile() }
                            .disabled(importing)
                    } label: {
                        Label("Import an audio file", systemImage: "waveform")
                        Text("Bring in an existing recording (mp3, m4a, wav). It is "
                             + "transcribed, its speakers separated, and summarised like a "
                             + "live meeting.")
                    }
                    LabeledContent {
                        Button(importing ? "Importing…" : "Choose transcript…") {
                            chooseTranscriptFile()
                        }
                        .disabled(importing)
                    } label: {
                        Label("Import a transcript", systemImage: "doc.text")
                        Text("Bring in a transcript that is already written up: "
                             + "markdown, text, or a subtitle export (vtt, srt), "
                             + "from this app, Granola, Teams, Otter, or another "
                             + "tool. It is read into speaker turns and summarised; "
                             + "there is no audio to transcribe. You can also drag "
                             + "one onto the window.")
                    }
                    LabeledContent {
                        Button(importing ? "Importing…" : "Choose CSV…") { chooseGranolaCSV() }
                            .disabled(importing)
                    } label: {
                        Label("Import from Granola", systemImage: "square.and.arrow.down")
                        Text("Import the CSV export from Granola (Settings, Profile, "
                             + "Generate CSV). Meetings come in with their transcript, "
                             + "summary, and folder, ready to search and chat.")
                    }
                    if let importStatus {
                        Text(importStatus).font(.caption).foregroundStyle(.secondary)
                    }
                }

                RecordingShortcutSection()

                MeetingPromptSection()

                Section("Appearance") {
                    Picker("Font", selection: $fontDesign) {
                        ForEach(Appearance.designs, id: \.raw) { design in
                            Text(design.name).tag(design.raw)
                        }
                    }
                    HStack {
                        Text("Size")
                        Slider(value: $baseFontSize, in: 11...18, step: 1)
                        Text("\(Int(baseFontSize)) pt")
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }
                    Text("The quick brown fox jumps over the lazy dog.")
                        .font(Appearance.font(size: baseFontSize, design: fontDesign))
                        .foregroundStyle(.secondary)
                }

                OwnerNameSection()

                LMStudioTokenSection()

                LMStudioModelSection()

                StorageSection()

                SharedVaultSection()

                Section("Summaries") {
                    LabeledContent {
                        Button("Open") { model.editSummaryPrompt() }
                    } label: {
                        Label("Summary prompt", systemImage: "square.and.pencil")
                        Text("Changes take effect on the next summary, no restart.")
                    }
                    LabeledContent {
                        Button(promptRestored ? "Restored" : "Restore") { restorePrompt() }
                            .disabled(promptRestored)
                    } label: {
                        Label("Granola-style default", systemImage: "sparkles")
                        Text("Replace this vault's summary prompt with the latest "
                             + "bullet-point default, then use Regenerate on a meeting.")
                    }
                }

                Section("Troubleshooting") {
                    LabeledContent {
                        Button("Show") { model.revealLogs() }
                    } label: {
                        Label("Logs", systemImage: "doc.text.magnifyingglass")
                        Text("What happened and where, never meeting content.")
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 480, height: 520)
    }

    private func restorePrompt() {
        Task {
            try? await model.client.restoreDefaultSummaryPrompt()
            promptRestored = true
        }
    }

    private func chooseAudioFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .mp3, .mpeg4Audio, .wav, .aiff]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let title = url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        importing = true
        importStatus = "Importing \(url.lastPathComponent)…"
        Task {
            defer { importing = false }
            do {
                _ = try await model.client.importAudioFile(path: url.path, title: title)
                await model.refreshLibrary()
                importStatus = "Imported \(url.lastPathComponent). It is in the library now "
                    + "and will fill in as it transcribes and summarises."
            } catch {
                importStatus = "Could not import \(url.lastPathComponent): \(error.localizedDescription)"
            }
        }
    }

    private func chooseTranscriptFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, .text]
        panel.allowsOtherFileTypes = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importing = true
        importStatus = "Importing \(url.lastPathComponent)…"
        Task {
            defer { importing = false }
            do {
                // The transcript's own front matter or heading names the
                // meeting where it has one, so no title is forced here.
                _ = try await model.client.importTranscriptFile(path: url.path, title: nil)
                await model.refreshLibrary()
                importStatus = "Imported \(url.lastPathComponent). It is in the library now "
                    + "and will fill in as it summarises."
            } catch {
                importStatus = "Could not import \(url.lastPathComponent): \(error.localizedDescription)"
            }
        }
    }

    private func chooseGranolaCSV() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let url = panel.url,
              let csv = try? String(contentsOf: url, encoding: .utf8) else { return }
        importing = true
        importStatus = "Importing…"
        Task {
            defer { importing = false }
            do {
                let result = try await model.client.importGranolaCSV(csv)
                await model.refreshLibrary()
                if result.imported == 0 && result.total_rows == 0 && !result.warnings.isEmpty {
                    importStatus = result.warnings.joined(separator: " ")
                } else {
                    // A full tally, so every line of the CSV is accounted for.
                    var parts = ["\(result.total_rows) rows: \(result.imported) imported"]
                    if result.skipped > 0 { parts.append("\(result.skipped) already present") }
                    if result.empty > 0 { parts.append("\(result.empty) empty") }
                    if result.failed > 0 { parts.append("\(result.failed) failed") }
                    var status = parts.joined(separator: ", ") + "."
                    if !result.folders_created.isEmpty {
                        status += " New folders: \(result.folders_created.joined(separator: ", "))."
                    }
                    if !result.reconciled {
                        status += " Warning: the totals did not reconcile; see logs."
                    }
                    if let firstFailure = result.failures.first {
                        status += " First failure: row \(firstFailure.row) (\(firstFailure.title)): \(firstFailure.reason)"
                    }
                    importStatus = status
                }
            } catch {
                importStatus = "Import failed: \(error.localizedDescription)"
            }
        }
    }
}

/// How big the library is, what takes the space, and how long recordings
/// are kept. Nothing is removed without the person first seeing exactly what
/// a new setting would remove.
struct StorageSection: View {
    @EnvironmentObject var model: AppModel
    @State private var usage: LibraryStorage?
    @State private var keepDays: Int?
    @State private var archiveDir: String?
    @State private var pending: (keepDays: Int?, archiveDir: String?, preview: RetentionPreview)?
    @State private var confirming = false
    @State private var status: String?

    static let periods: [(label: String, days: Int?)] = [
        ("Forever", nil), ("1 year", 365), ("6 months", 182), ("90 days", 90), ("30 days", 30),
    ]

    private var size: (Int64) -> String { DiskSpace.format }

    var body: some View {
        Section("Storage") {
            if let usage {
                LabeledContent("Library") {
                    Text("\(size(usage.total_bytes)) for \(usage.meetings) meetings")
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Recordings \(size(usage.parts.recordings)) (\(usage.meetings_with_audio) meetings)")
                    if usage.parts.captures > 0 {
                        Text("Raw captures not in any meeting \(size(usage.parts.captures))")
                    }
                    Text("Transcripts, summaries and notes \(size(usage.parts.notes_and_transcripts))")
                    Text("Search index \(size(usage.parts.search_index)), other "
                         + "\(size(usage.parts.other))")
                }
                .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Last 30 days") {
                    Text("\(size(usage.last_30_days.bytes)) of recordings "
                         + "(\(String(format: "%.1f", usage.last_30_days.hours)) hours)")
                }
                LabeledContent("Disk") {
                    Text("\(size(usage.disk.free_bytes)) free of \(size(usage.disk.total_bytes))")
                        .foregroundStyle(DiskSpace.warning(freeBytes: usage.disk.free_bytes) == nil
                                         ? Color.primary : Color.orange)
                }
            } else {
                Text("Measuring…").foregroundStyle(.secondary)
            }

            Picker("Keep recordings for", selection: Binding(
                get: { keepDays }, set: { propose(keepDays: $0, archiveDir: archiveDir) })) {
                ForEach(Self.periods, id: \.label) { Text($0.label).tag($0.days) }
            }
            if keepDays != nil {
                Picker("After that", selection: Binding(
                    get: { archiveDir == nil ? "delete" : "move" },
                    set: { choice in
                        if choice == "delete" {
                            propose(keepDays: keepDays, archiveDir: nil)
                        } else {
                            chooseArchiveFolder()
                        }
                    })) {
                    Text("Delete the recording").tag("delete")
                    Text("Move it to a folder").tag("move")
                }
                if let archiveDir {
                    LabeledContent {
                        Button("Change…") { chooseArchiveFolder() }
                    } label: {
                        Text(archiveDir).font(.caption).lineLimit(2).truncationMode(.middle)
                    }
                }
            }
            Text("Recordings are only needed to process a meeting again. Transcripts, "
                 + "summaries, notes, screenshots, speakers and search are always kept. "
                 + "Meetings still processing, or with a problem, keep their recording.")
                .font(.caption).foregroundStyle(.secondary)
            if let problem = usage?.retention.problem {
                Text(problem).font(.caption).foregroundStyle(.orange)
            }
            if let status {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
        }
        .task { await load(resetChoice: true) }
        .confirmationDialog(confirmTitle, isPresented: $confirming, titleVisibility: .visible) {
            Button(pending?.archiveDir == nil ? "Delete recordings" : "Move recordings",
                   role: pending?.archiveDir == nil ? .destructive : nil) { apply() }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: {
            Text(confirmMessage)
        }
    }

    private var confirmTitle: String {
        guard let pending else { return "" }
        let what = "\(pending.preview.meetings) meeting\(pending.preview.meetings == 1 ? "" : "s")"
        return pending.archiveDir == nil
            ? "Delete the recordings of \(what)?"
            : "Move the recordings of \(what)?"
    }

    private var confirmMessage: String {
        guard let pending else { return "" }
        let amount = "\(String(format: "%.1f", pending.preview.hours)) hours, "
            + "\(size(pending.preview.bytes))"
        let rest = "Transcripts, summaries and notes are kept. From now on, recordings are "
            + "removed as they pass that age."
        if let folder = pending.archiveDir {
            return "Recordings older than the period (\(amount)) move to \(folder). \(rest)"
        }
        return "Recordings older than the period (\(amount)) are deleted and cannot be "
            + "recovered. \(rest)"
    }

    private func load(resetChoice: Bool) async {
        guard let loaded = try? await model.client.storage() else { return }
        usage = loaded
        if resetChoice {
            keepDays = loaded.retention.keep_days
            archiveDir = loaded.retention.archive_dir
        }
    }

    private func chooseArchiveFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Move recordings here"
        panel.message = "Choose where old recordings go, such as an external drive. "
            + "They are moved there, never copied anywhere else."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        propose(keepDays: keepDays, archiveDir: url.path)
    }

    /// Show what the choice would remove now, and save only on a yes. Keeping
    /// recordings for longer removes nothing, so it is saved at once.
    private func propose(keepDays newDays: Int?, archiveDir newDir: String?) {
        status = nil
        Task {
            do {
                guard let days = newDays else {
                    try await save(keepDays: nil, archiveDir: nil)
                    return
                }
                let preview = try await model.client.retentionPreview(keepDays: days)
                if preview.meetings == 0 {
                    try await save(keepDays: days, archiveDir: newDir)
                } else {
                    pending = (days, newDir, preview)
                    confirming = true
                }
            } catch {
                status = error.localizedDescription
            }
        }
    }

    private func apply() {
        guard let pending else { return }
        Task {
            do {
                try await save(keepDays: pending.keepDays, archiveDir: pending.archiveDir)
                status = pending.archiveDir == nil
                    ? "Deleting old recordings…" : "Moving old recordings…"
                try? await Task.sleep(for: .seconds(3))
                await load(resetChoice: false)
                status = nil
            } catch {
                status = error.localizedDescription
            }
            self.pending = nil
        }
    }

    private func save(keepDays newDays: Int?, archiveDir newDir: String?) async throws {
        try await model.client.setRetention(keepDays: newDays, archiveDir: newDir)
        keepDays = newDays
        archiveDir = newDays == nil ? nil : newDir
        await load(resetChoice: false)
        model.checkDiskSpace()
    }
}

struct MeetingPromptSection: View {
    @EnvironmentObject var model: AppModel
    @AppStorage(MeetingPromptPreference.enabledKey) private var enabled = true
    @AppStorage(StopReminderPreference.enabledKey) private var stopReminder = true

    var body: some View {
        Section("Meeting detection") {
            Toggle("Ask to record when a meeting starts", isOn: $enabled)
                .onChange(of: enabled) { _, _ in model.meetingPrompt.refresh() }
            Text("A small pop-up appears in the top-right corner, over any app, when a "
                 + "calendar meeting is due or a call app (Teams, Zoom, Slack, Webex, "
                 + "FaceTime, or a browser for Meet) starts using the microphone. It "
                 + "never records without your click. Recording can always be started "
                 + "by hand or with the shortcut.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Show a sample") { model.meetingPrompt.showSample() }
            Toggle("Ask whether to stop when the meeting looks over", isOn: $stopReminder)
            Text("The same pop-up asks whether the meeting has ended, 5 minutes after "
                 + "the call app releases the microphone, 5 minutes after a calendar "
                 + "meeting's end, or after 5 minutes of silence. Click Stop recording, "
                 + "or Keep recording to be asked again after 30 minutes. A calendar "
                 + "meeting past its end stops on its own after 15 quiet minutes with "
                 + "no answer.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct OwnerNameSection: View {
    @EnvironmentObject var model: AppModel
    @State private var name = ""
    @State private var loaded = false

    var body: some View {
        Section("Your name") {
            Text("Recordings capture your microphone and the call audio as two "
                 + "separate channels. Your microphone is labelled with this name, "
                 + "so you never need naming, and only the remote voices are "
                 + "separated.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("Your name", text: $name)
                    .softField()
                Button("Save") {
                    Task { try? await model.client.setOwnerName(name) }
                }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .task {
            guard !loaded else { return }
            loaded = true
            name = (try? await model.client.ownerName()) ?? "Me"
        }
    }
}

/// LM Studio can be set to require an API token (Developer, Server
/// Settings, Require Authentication). The token goes to the backend, which
/// keeps it in the Keychain and sends it with every request to LM Studio.
struct LMStudioTokenSection: View {
    @EnvironmentObject var model: AppModel
    @State private var token = ""
    @State private var stored = false
    @State private var status: String?
    @State private var saving = false

    var body: some View {
        Section("LM Studio") {
            Text("If LM Studio requires authentication, paste its API token here. "
                 + "LM Studio makes the token under Developer, Server Settings. "
                 + "The token is kept in the macOS Keychain, never in the vault.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                SecureField(stored ? "A token is set. Paste a new one to replace it."
                                   : "API token", text: $token)
                    .softField()
                Button(saving ? "Saving…" : "Save") { save() }
                    .disabled(saving || token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if stored {
                    Button("Remove") { remove() }.disabled(saving)
                }
            }
            if let status {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
        }
        .task {
            stored = (try? await model.client.lmStudioTokenStored()) ?? false
        }
    }

    private func save() {
        saving = true
        Task {
            defer { saving = false }
            do {
                let state = try await model.client.setLMStudioToken(token)
                token = ""
                stored = true
                status = Self.describe(state)
            } catch {
                status = "The token could not be saved: \(error.localizedDescription)"
            }
        }
    }

    private func remove() {
        saving = true
        Task {
            defer { saving = false }
            if let state = try? await model.client.removeLMStudioToken() {
                stored = false
                status = state == "token_rejected"
                    ? "Token removed. LM Studio still requires one, so summaries wait."
                    : "Token removed. " + Self.describe(state)
            }
        }
    }

    static func describe(_ state: String) -> String {
        switch state {
        case "ready": return "LM Studio accepts the token."
        case "token_rejected": return "LM Studio refused the token. Check it and try again."
        case "no_model_loaded": return "LM Studio accepts the token. Load a model to get summaries."
        default: return "LM Studio is not reachable at the moment. The token is saved."
        }
    }
}

struct LMStudioModelSection: View {
    @EnvironmentObject var model: AppModel
    @State private var chosen = ""
    @State private var models: [BackendClient.LMStudioModel] = []
    @State private var loaded = false
    @State private var status: String?

    var body: some View {
        Section("Summary model") {
            Text("The LM Studio model that writes summaries and answers questions. "
                 + "A large dense model can be very slow on long meetings. "
                 + "A model that is not loaded loads when it is first used.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Model", selection: $chosen) {
                Text("Automatic (the first loaded model)").tag("")
                ForEach(choices, id: \.self) { id in
                    Text(label(id)).tag(id)
                }
            }
            .disabled(!loaded)
            .onChange(of: chosen) { _, newValue in
                guard loaded else { return }
                save(newValue)
            }
            HStack {
                Button("Refresh list") { Task { await refresh() } }
                if let status {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .task { await refresh() }
    }

    /// The offered models, plus the chosen one if LM Studio no longer lists it,
    /// so the picker never loses the current choice.
    private var choices: [String] {
        var ids = models.map(\.id)
        if !chosen.isEmpty && !ids.contains(chosen) { ids.insert(chosen, at: 0) }
        return ids
    }

    private func label(_ id: String) -> String {
        guard let entry = models.first(where: { $0.id == id }) else { return "\(id) (not offered)" }
        return entry.loaded ? "\(id) (loaded)" : id
    }

    private func refresh() async {
        loaded = false
        do {
            let result = try await model.client.lmStudioModels()
            models = result.models
            chosen = result.model
            status = models.isEmpty ? "LM Studio is not reachable, or it refused the token." : nil
        } catch {
            status = "The model list could not be read: \(error.localizedDescription)"
        }
        // Set after the values, so loading them does not count as a choice.
        DispatchQueue.main.async { loaded = true }
    }

    private func save(_ id: String) {
        Task {
            do {
                _ = try await model.client.setLMStudioModel(id)
                status = id.isEmpty ? "Summaries use the first loaded model."
                                    : "Summaries use \(id) from now on."
            } catch {
                status = "The model could not be saved: \(error.localizedDescription)"
            }
        }
    }
}

/// A vault shared with another Mac through a sync tool (Syncthing). Each Mac
/// keeps its own library index, so each looks for the other Mac's meetings:
/// at start, every 2 minutes while idle, and on this button.
struct SharedVaultSection: View {
    @EnvironmentObject var model: AppModel
    @State private var macName = ""
    @State private var status: String?
    @State private var scanning = false

    var body: some View {
        Section("Vault shared with another Mac") {
            Text("If a sync tool shares this vault with another Mac, meetings from that "
                 + "Mac show here automatically, within about 2 minutes. Their audio "
                 + "stays on the Mac that recorded them. A meeting you delete here is "
                 + "deleted on both Macs.")
                .font(.caption).foregroundStyle(.secondary)
            if !macName.isEmpty {
                LabeledContent("This Mac's name in new meeting folders", value: macName)
            }
            HStack {
                Button(scanning ? "Rescanning…" : "Rescan the vault") { rescan() }
                    .disabled(scanning)
                if let status {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .task { macName = (try? await model.client.macName()) ?? "" }
    }

    private func rescan() {
        scanning = true
        Task {
            defer { scanning = false }
            do {
                let scan = try await model.client.rescanVault()
                status = Self.summary(scan)
                await model.refreshLibrary()
            } catch {
                status = "The vault could not be scanned: \(error.localizedDescription)"
            }
        }
    }

    static func summary(_ scan: BackendClient.VaultScan) -> String {
        if scan.imported + scan.updated + scan.removed + scan.held == 0 {
            return "No changes from the other Mac."
        }
        var parts = ["\(scan.imported) added", "\(scan.updated) updated",
                     "\(scan.removed) removed"]
        if scan.held > 0 {
            parts.append("\(scan.held) not removed, because too many looked deleted at once")
        }
        return parts.joined(separator: ", ") + "."
    }
}

struct RecordingShortcutSection: View {
    @AppStorage(RecordShortcut.key) private var recordShortcutKey = RecordShortcut.defaultKey
    @AppStorage(RecordShortcut.modifiersKey) private var modifierRaw = RecordShortcut.defaultModifiers.rawValue
    @State private var registered = true

    private let keyChoices: [String] =
        (UnicodeScalar("a").value...UnicodeScalar("z").value).compactMap { UnicodeScalar($0).map(String.init) }
        + (0...9).map(String.init)

    var body: some View {
        Section("Recording shortcut") {
            Text("A system-wide shortcut that starts and stops recording even when "
                 + "another app, such as your call, has focus. Changes are saved and "
                 + "take effect immediately.")
                .font(.caption).foregroundStyle(.secondary)
            modifiers
            Picker("Key", selection: $recordShortcutKey) {
                ForEach(keyChoices, id: \.self) { Text($0.uppercased()).tag($0) }
            }
            .frame(maxWidth: 160)
            LabeledContent("Shortcut") {
                Text(RecordShortcut.displayString())
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(registered ? Color.primary : Color.orange)
            }
            if !registered {
                Label("This combination could not be registered. It needs at least one "
                      + "modifier, or another app may already use it.",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .onChange(of: recordShortcutKey) { _, _ in apply() }
        .onChange(of: modifierRaw) { _, _ in apply() }
        .onAppear { registered = GlobalHotKey.shared.applyFromDefaults() }
    }

    private var modifiers: some View {
        HStack(spacing: 14) {
            Text("Modifiers").foregroundStyle(.secondary)
            Toggle("\u{2303}", isOn: modifier(.control)).help("Control")
            Toggle("\u{2325}", isOn: modifier(.option)).help("Option")
            Toggle("\u{21E7}", isOn: modifier(.shift)).help("Shift")
            Toggle("\u{2318}", isOn: modifier(.command)).help("Command")
        }
        .toggleStyle(.checkbox)
    }

    private func modifier(_ mod: ShortcutModifiers) -> Binding<Bool> {
        Binding(
            get: { ShortcutModifiers(rawValue: modifierRaw).contains(mod) },
            set: { on in
                var set = ShortcutModifiers(rawValue: modifierRaw)
                if on { set.insert(mod) } else { set.remove(mod) }
                modifierRaw = set.rawValue
            })
    }

    private func apply() {
        registered = GlobalHotKey.shared.applyFromDefaults()
    }
}

struct StatusBanner: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if let supervisor = model.supervisor {
            SupervisorBanner(supervisor: supervisor)
        }
        if let warning = model.lowDiskWarning {
            Label(warning, systemImage: "externaldrive.badge.exclamationmark")
                .padding(8)
                .frame(maxWidth: .infinity)
                .background(.orange.opacity(0.25))
        }
    }
}

struct SupervisorBanner: View {
    @ObservedObject var supervisor: BackendSupervisor

    var message: String? {
        switch supervisor.state {
        case .starting:
            return "Starting the backend."
        case .running(let lmstudio) where lmstudio == "unreachable":
            return "LM Studio is not reachable on port 1234. Transcripts still "
                 + "process; summaries wait until it is back."
        case .running(let lmstudio) where lmstudio == "token_rejected":
            return "LM Studio needs an API token. Add it in Settings, under LM Studio. "
                 + "Summaries wait until the token works."
        case .running(let lmstudio) where lmstudio == "no_model_loaded":
            return "LM Studio is running with no model loaded. Load one to get summaries."
        case .running:
            return nil
        case .down(let reason):
            return reason
        }
    }

    var body: some View {
        if let message {
            Text(message)
                .padding(8)
                .frame(maxWidth: .infinity)
                .background(.yellow.opacity(0.2))
        }
    }
}

/// The Folders / Date switch above the library. Its own view, reading only
/// its own setting, so a library refresh never re-measures it: measuring a
/// segmented control is unusually costly in SwiftUI on macOS (each pass tears
/// down and rebuilds observation tracking for the segment labels), and it was
/// the single biggest cost in the idle redraws that made the app slow.
private struct LibraryGroupingPicker: View {
    @AppStorage("libraryGrouping") private var grouping = "folders"

    var body: some View {
        Picker("", selection: $grouping) {
            Text("Folders").tag("folders")
            Text("Date").tag("date")
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }
}

struct LibraryList: View {
    @EnvironmentObject var model: AppModel
    // Folders start expanded; a folder the user collapses is remembered here.
    @State private var collapsed: Set<String> = []
    @AppStorage("libraryGrouping") private var grouping = "folders"
    // Right-click actions mirror the meeting view's three-dots menu, with the
    // same confirmations before anything destructive or edit-clobbering.
    @State private var pendingDelete: MeetingSummaryRow?
    @State private var pendingRegenerateID: String?

    var body: some View {
        VStack(spacing: 0) {
            LibraryGroupingPicker()
            Divider()
            if grouping == "date" { dateList } else { folderList }
        }
        .navigationSplitViewColumnWidth(min: 240, ideal: 300)
        .alert("Delete this meeting?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            Button("Delete", role: .destructive) {
                guard let meeting = pendingDelete else { return }
                Task {
                    try? await model.client.deleteMeeting(meeting.id)
                    if model.selectedMeetingID == meeting.id { model.selectedMeetingID = nil }
                    await model.refreshLibrary()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The recording, transcript, summary, and notes are removed "
                 + "from the vault. Voices you have named stay remembered.")
        }
        .alert("Regenerate the summary?", isPresented: Binding(
            get: { pendingRegenerateID != nil }, set: { if !$0 { pendingRegenerateID = nil } })) {
            Button("Regenerate") {
                guard let id = pendingRegenerateID else { return }
                Task {
                    try? await model.client.regenerateSummary(id)
                    await model.refreshLibrary()
                }
            }
            Button("Keep my edits", role: .cancel) {}
        } message: {
            Text("You have edited this summary by hand. Regenerating replaces "
                 + "your edits with a fresh summary written from the transcript "
                 + "and the current notes.")
        }
    }

    private var folderList: some View {
        List(selection: $model.selectedMeetingID) {
            ForEach(model.library) { group in
                Section(isExpanded: expanded(group.id)) {
                    ForEach(group.meetings) { meeting in
                        meetingRow(meeting).tag(meeting.id)
                    }
                } header: {
                    Text(group.folder ?? "Unfiled")
                }
            }
        }
        .listStyle(.sidebar)
        .contextMenu(forSelectionType: String.self) { rowMenu(for: $0) }
        .refreshable { await model.refreshLibrary() }
        .task { await model.refreshLibrary() }
    }

    private var dateBuckets: [(name: String, meetings: [MeetingSummaryRow])] {
        let now = Date()
        let all = model.library.flatMap(\.meetings)
            .sorted { $0.started_at > $1.started_at }
        var byBucket: [String: [MeetingSummaryRow]] = [:]
        for meeting in all {
            byBucket[DateGrouping.bucket(for: meeting.started_at, now: now), default: []].append(meeting)
        }
        return byBucket
            .sorted { DateGrouping.sortIndex(of: $0.key) < DateGrouping.sortIndex(of: $1.key) }
            .map { ($0.key, $0.value) }
    }

    private var dateList: some View {
        List(selection: $model.selectedMeetingID) {
            ForEach(dateBuckets, id: \.name) { bucket in
                Section(bucket.name) {
                    ForEach(bucket.meetings) { meeting in
                        meetingRow(meeting, showFolder: true, showTime: true).tag(meeting.id)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .contextMenu(forSelectionType: String.self) { rowMenu(for: $0) }
        .refreshable { await model.refreshLibrary() }
    }

    private func expanded(_ id: String) -> Binding<Bool> {
        Binding(
            get: { !collapsed.contains(id) },
            set: { isExpanded in
                if isExpanded { collapsed.remove(id) } else { collapsed.insert(id) }
            })
    }

    private func meetingRow(_ meeting: MeetingSummaryRow, showFolder: Bool = false,
                            showTime: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(meeting.title).fontWeight(.medium)
            HStack(spacing: 6) {
                Text(meeting.date)
                if showTime, let time = DateGrouping.timeOfDay(meeting.started_at) {
                    Text(time)
                }
                if showFolder, let folder = meeting.folder {
                    Text(folder)
                } else if !meeting.attendees.isEmpty {
                    Text(meeting.attendees.joined(separator: ", "))
                        .lineLimit(1)
                }
                StatusLabel(meeting: meeting)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    /// The row actions, as one list-level context menu keyed on the right-clicked
    /// item. This replaces a per-row `.contextMenu`, which is a heavy per-row
    /// cost that made selecting and scrolling a large library sluggish; the
    /// list-level menu is built lazily only when a row is actually right-clicked.
    /// The row does not carry the vault path or the edited flag, so those are
    /// fetched on demand; the confirmations match the detail screen's exactly.
    @ViewBuilder
    private func rowMenu(for ids: Set<String>) -> some View {
        if let id = ids.first, let meeting = meetingByID(id) {
            Button("Reveal in Finder") {
                Task {
                    if let detail = try? await model.client.meeting(id) {
                        model.revealInFinder(path: detail.reveal_path)
                    }
                }
            }
            Button("Copy Link") { model.copyNoteLink(meetingID: id) }
            Button("Regenerate summary") {
                Task {
                    guard let detail = try? await model.client.meeting(id) else { return }
                    if detail.summary_edited == 1 {
                        pendingRegenerateID = id
                    } else {
                        try? await model.client.regenerateSummary(id)
                        await model.refreshLibrary()
                    }
                }
            }
            // No transcript to summarise yet while the recording is still being
            // captured or transcribed; the detail menu disables on the same rule.
            .disabled(["recording", "queued", "transcribing"].contains(meeting.processing_status))
            Divider()
            Button("Delete meeting", role: .destructive) { pendingDelete = meeting }
        }
    }

    private func meetingByID(_ id: String) -> MeetingSummaryRow? {
        for group in model.library {
            if let meeting = group.meetings.first(where: { $0.id == id }) { return meeting }
        }
        return nil
    }
}

struct StatusLabel: View {
    let meeting: MeetingSummaryRow

    var body: some View {
        switch meeting.processing_status {
        case "ready" where meeting.summary_status == "pending":
            Text("summary pending").foregroundStyle(.orange)
        case "ready":
            EmptyView()
        case "failed":
            Text("failed: \(meeting.failed_stage ?? "processing")").foregroundStyle(.red)
        case "recording":
            Label("recording", systemImage: "record.circle.fill").foregroundStyle(.red)
        default:
            Text(meeting.processing_status).foregroundStyle(.blue)
        }
    }
}

struct RecordingBar: View {
    @EnvironmentObject var model: AppModel
    // Observed directly: the level meters live on the capture controller, and
    // a nested ObservableObject does not republish through AppModel.
    @ObservedObject var capture: CaptureController
    @ObservedObject var calendar: CalendarWatcher
    @ObservedObject var microphones: MicrophoneListModel
    @State private var showSettings = false

    var body: some View {
        VStack(spacing: 0) {
            if let offer = calendar.offer, !capture.isCapturing {
                HStack(spacing: 10) {
                    Image(systemName: "calendar.badge.clock")
                    Text(offer.reason)
                    if !offer.attendees.isEmpty {
                        Text(offer.attendees.map(\.name).joined(separator: ", "))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button("Start recording") { accept(offer) }
                        .buttonStyle(.borderedProminent)
                    Button("Not now") { calendar.dismiss() }
                }
                .font(.callout)
                .padding(8)
                .background(.blue.opacity(0.12))
            }
            recordingControls
        }
    }

    private func accept(_ offer: CalendarWatcher.Offer) {
        model.acceptOffer(offer)
    }

    private var recordingControls: some View {
        HStack(spacing: 14) {
            if capture.isCapturing {
                Label("Recording", systemImage: "record.circle.fill")
                    .foregroundStyle(.red)
                LevelBar(label: "Microphone", level: capture.microphoneLevel)
                LevelBar(label: "System audio", level: capture.systemLevel)
                if capture.microphoneWarning {
                    Label("Your microphone isn't being recorded. Reconnecting…",
                          systemImage: "mic.slash")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if capture.systemAudioWarning {
                    Label("The call audio isn't being recorded. Reconnecting…",
                          systemImage: "speaker.slash")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            // The microphone can be changed at any time, including mid-recording.
            Picker("Microphone", selection: $microphones.selection) {
                ForEach(microphones.devices) { device in
                    Text(device.name).tag(Optional(device))
                }
            }
            .frame(maxWidth: capture.isCapturing ? 220 : 300)
            .onChange(of: microphones.selection) { _, newValue in
                if capture.isCapturing, let device = newValue {
                    Task { await capture.switchInput(to: device.captureDeviceID) }
                }
            }
            Spacer()
            if let message = model.lastRecordingMessage {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.borderless)
            .help("Settings")
        }
        .padding(10)
        .sheet(isPresented: $showSettings) {
            SettingsSheet().environmentObject(model)
        }
    }
}

struct LevelBar: View {
    let label: String
    let level: Float

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            ProgressView(value: min(1, level * 3))
                .frame(width: 130)
        }
    }
}
