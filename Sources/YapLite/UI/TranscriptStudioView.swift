import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum StudioPaneMode: String, CaseIterable, Identifiable {
    case transcript = "Transcript"
    case split = "Split"
    case notes = "AI Notes"

    var id: String { rawValue }
}

struct TranscriptStudioView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var searchQuery: String = ""
    @State private var showingSettings: Bool = false
    @State private var paneMode: StudioPaneMode = .split
    @State private var editingSpeakerId: String? = nil
    @State private var speakerAliasDraft: String = ""

    private var filteredSessions: [RecordingSession] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return viewModel.sessions }
        return viewModel.sessions.filter { session in
            session.title.localizedCaseInsensitiveContains(q)
                || session.plainText.localizedCaseInsensitiveContains(q)
                || (session.geminiNotes?.localizedCaseInsensitiveContains(q) ?? false)
                || session.segments.contains(where: { $0.text.localizedCaseInsensitiveContains(q) })
        }
    }

    private var selectedSession: RecordingSession? {
        if let id = viewModel.selectedSessionID,
           let match = viewModel.sessions.first(where: { $0.id == id }) {
            return match
        }
        return viewModel.sessions.first
    }

    var body: some View {
        NavigationSplitView {
            sidebarContent
                .navigationSplitViewColumnWidth(min: 240, ideal: 270, max: 340)
        } detail: {
            if let session = selectedSession {
                sessionDetailView(session)
            } else {
                emptyStateView
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    viewModel.toggleRecordingFromUI()
                } label: {
                    Label(
                        viewModel.isRecording ? "Stop (\(TranscriptSegmentRecord.formatTimestamp(viewModel.recordingElapsed)))" : "Record",
                        systemImage: viewModel.isRecording ? "stop.circle.fill" : "record.circle"
                    )
                }
                .disabled(viewModel.isBusy)

                Button {
                    viewModel.importAndTranscribeFile()
                } label: {
                    Label("Import Audio", systemImage: "waveform.badge.plus")
                }
                .disabled(viewModel.isBusy || viewModel.isRecording)

                Button {
                    showingSettings = true
                } label: {
                    Label("Preferences", systemImage: "slider.horizontal.3")
                }
            }
        }
        .sheet(isPresented: $showingSettings) {
            PreferencesSheetView(viewModel: viewModel)
        }
        .frame(minWidth: 920, minHeight: 580)
    }

    // MARK: - Sidebar

    private var sidebarContent: some View {
        List(selection: $viewModel.selectedSessionID) {
            ForEach(filteredSessions) { session in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Text(session.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        if viewModel.summarizingSessionIDs.contains(session.id) {
                            ProgressView()
                                .controlSize(.mini)
                        } else if session.geminiNotes != nil {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10))
                                .foregroundStyle(.teal)
                                .help("Gemini notes generated")
                        }
                    }

                    Text(session.plainText.isEmpty ? "No speech detected" : session.plainText)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)

                    HStack(spacing: 6) {
                        Image(systemName: session.captureMode.symbolName)
                            .font(.system(size: 9.5))
                        Text(TranscriptSegmentRecord.formatTimestamp(session.durationSeconds))
                            .font(.system(size: 10, design: .monospaced))
                        Text("•")
                        Text("\(max(1, session.uniqueSpeakers.count)) spk")
                            .font(.system(size: 10))
                    }
                    .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 4)
                .tag(session.id)
                .contextMenu {
                    Button("Summarize with \(viewModel.notesCLIProvider.shortName) CLI") {
                        viewModel.generateGeminiNotes(for: session.id)
                    }
                    Divider()
                    Button("Copy Plain Text") {
                        AutoPasteService.copyToClipboard(session.plainText)
                    }
                    Button("Copy Diarized Transcript") {
                        AutoPasteService.copyToClipboard(session.formattedTranscript(includeTimestamps: true))
                    }
                    if let notes = session.geminiNotes {
                        Button("Copy AI Notes (Markdown)") {
                            AutoPasteService.copyToClipboard(notes)
                        }
                    }
                    if session.audioFileName != nil {
                        Button("Reveal Audio File in Finder") {
                            viewModel.revealAudioInFinder(for: session)
                        }
                    }
                    Divider()
                    Button("Delete Recording", role: .destructive) {
                        viewModel.deleteSession(session)
                    }
                }
            }
        }
        .searchable(text: $searchQuery, prompt: "Search transcripts & notes")
    }

    // MARK: - Session Detail

    private func sessionDetailView(_ session: RecordingSession) -> some View {
        let isSummarizing = viewModel.summarizingSessionIDs.contains(session.id)

        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    TextField(
                        "Session Title",
                        text: Binding(
                            get: { session.title },
                            set: { viewModel.renameSession(sessionID: session.id, newTitle: $0) }
                        )
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 18, weight: .semibold))

                    Spacer()

                    Picker("", selection: $paneMode) {
                        ForEach(StudioPaneMode.allCases) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 230)

                    Button {
                        if paneMode == .transcript {
                            paneMode = .split
                        }
                        viewModel.generateGeminiNotes(for: session.id)
                    } label: {
                        if isSummarizing {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text("Summarizing…")
                            }
                        } else {
                            Label(
                                session.geminiNotes == nil ? "AI Notes" : "Regenerate",
                                systemImage: "sparkles"
                            )
                        }
                    }
                    .controlSize(.small)
                    .disabled(isSummarizing || session.plainText.isEmpty)

                    if session.audioFileName != nil {
                        Button {
                            viewModel.togglePlayback(for: session)
                        } label: {
                            Label(
                                viewModel.playingSessionID == session.id ? "Stop" : "Play",
                                systemImage: viewModel.playingSessionID == session.id ? "stop.fill" : "play.fill"
                            )
                        }
                        .controlSize(.small)
                    }

                    Menu {
                        if let notes = session.geminiNotes {
                            Button("Copy Gemini Notes (Markdown)") {
                                AutoPasteService.copyToClipboard(notes)
                            }
                            Divider()
                        }
                        Button("Copy Plain Text") {
                            AutoPasteService.copyToClipboard(session.plainText)
                        }
                        Button("Copy Speaker-Labeled (No Timestamps)") {
                            AutoPasteService.copyToClipboard(session.formattedTranscript(includeTimestamps: false))
                        }
                        Button("Copy Full Timestamped Transcript") {
                            AutoPasteService.copyToClipboard(session.formattedTranscript(includeTimestamps: true))
                        }
                        Divider()
                        Button("Export Markdown File (.md)…") {
                            exportMarkdownBundle(for: session)
                        }
                        if session.audioFileName != nil {
                            Button("Reveal Audio File in Finder") {
                                viewModel.revealAudioInFinder(for: session)
                            }
                        }
                    } label: {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                    .controlSize(.small)
                }

                HStack(spacing: 14) {
                    Label(session.captureMode.title, systemImage: session.captureMode.symbolName)
                    Text("•")
                    Text("Duration \(TranscriptSegmentRecord.formatTimestamp(session.durationSeconds))")
                    Text("•")
                    Text(String(format: "MOSS %@ • %.1f× real-time", session.modelVariant, session.realtimeThroughput))
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

                if !session.uniqueSpeakers.isEmpty {
                    speakerRenameStrip(session)
                }
            }
            .padding(18)

            Divider()

            if let err = viewModel.errorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(err)
                        .font(.system(size: 11.5))
                    Spacer()
                    Button("Dismiss") {
                        viewModel.errorMessage = nil
                    }
                    .controlSize(.mini)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(Color.red.opacity(0.09))
                Divider()
            }

            switch paneMode {
            case .transcript:
                transcriptScrollPane(session)
            case .notes:
                GeminiNotesPaneView(
                    session: session,
                    providerName: viewModel.notesCLIProvider.shortName,
                    isSummarizing: isSummarizing,
                    onGenerate: { viewModel.generateGeminiNotes(for: session.id) }
                )
            case .split:
                HSplitView {
                    transcriptScrollPane(session)
                        .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)

                    GeminiNotesPaneView(
                        session: session,
                        providerName: viewModel.notesCLIProvider.shortName,
                        isSummarizing: isSummarizing,
                        onGenerate: { viewModel.generateGeminiNotes(for: session.id) }
                    )
                    .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private func transcriptScrollPane(_ session: RecordingSession) -> some View {
        ScrollView {
            if session.segments.isEmpty {
                Text(session.plainText.isEmpty ? "No speech segments decoded." : session.plainText)
                    .font(.system(size: 13.5))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            } else {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(session.segments) { segment in
                        SegmentRowView(
                            segment: segment,
                            displayName: session.displayName(for: segment.speakerId),
                            speakerColor: Self.color(for: segment.speakerId)
                        )
                    }
                }
                .padding(18)
            }
        }
    }

    private func exportMarkdownBundle(for session: RecordingSession) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType.plainText]
        let safeTitle = session.title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        panel.nameFieldStringValue = "\(safeTitle).md"

        guard panel.runModal() == .OK, let url = panel.url else { return }

        var md = "# \(session.title)\n\n"
        if let notes = session.geminiNotes, !notes.isEmpty {
            md += notes + "\n\n---\n\n"
        }
        md += "## Full Diarized Transcript\n\n"
        md += session.formattedTranscript(includeTimestamps: true) + "\n"
        try? md.write(to: url, atomically: true, encoding: .utf8)
    }

    private func speakerRenameStrip(_ session: RecordingSession) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Text("Speakers (click to rename):")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)

                ForEach(session.uniqueSpeakers, id: \.self) { speakerId in
                    let tint = Self.color(for: speakerId)
                    Button {
                        speakerAliasDraft = session.speakerAliases[speakerId] ?? ""
                        editingSpeakerId = speakerId
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(tint)
                                .frame(width: 7, height: 7)
                            Text(session.displayName(for: speakerId))
                                .font(.system(size: 11.5, weight: .medium))
                            if session.speakerAliases[speakerId] != nil {
                                Text("(\(speakerId))")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                            Image(systemName: "pencil")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(tint.opacity(0.12))
                        )
                    }
                    .buttonStyle(.plain)
                    .popover(
                        isPresented: Binding(
                            get: { editingSpeakerId == speakerId },
                            set: { if !$0 { editingSpeakerId = nil } }
                        )
                    ) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Rename \(speakerId)")
                                .font(.system(size: 12, weight: .semibold))
                            TextField("e.g. Mandar, Host, Alex", text: $speakerAliasDraft)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 190)
                                .onSubmit {
                                    viewModel.renameSpeaker(
                                        sessionID: session.id,
                                        speakerId: speakerId,
                                        newName: speakerAliasDraft
                                    )
                                    editingSpeakerId = nil
                                }
                            HStack {
                                Button("Reset") {
                                    viewModel.renameSpeaker(sessionID: session.id, speakerId: speakerId, newName: "")
                                    editingSpeakerId = nil
                                }
                                Spacer()
                                Button("Save") {
                                    viewModel.renameSpeaker(
                                        sessionID: session.id,
                                        speakerId: speakerId,
                                        newName: speakerAliasDraft
                                    )
                                    editingSpeakerId = nil
                                }
                                .buttonStyle(.borderedProminent)
                            }
                            .controlSize(.small)
                        }
                        .padding(12)
                    }
                }
            }
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 12) {
            Image(systemName: "waveform.badge.mic")
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
            Text("No Recordings Yet")
                .font(.system(size: 16, weight: .semibold))
            Text("Press \(viewModel.hotkeyPreset.displayString) anywhere to capture System Audio + Mic (no BlackHole required),\ndiarize locally with MOSS, and generate structured takeaways & reminders with Gemini CLI.")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 480)

            HStack(spacing: 10) {
                Button("Start Recording") {
                    viewModel.toggleRecordingFromUI()
                }
                .buttonStyle(.borderedProminent)

                Button("Preferences…") {
                    showingSettings = true
                }
                .buttonStyle(.bordered)
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    static func color(for speakerId: String) -> Color {
        let palette: [Color] = [.blue, .teal, .orange, .indigo, .mint, .pink, .brown]
        let digits = speakerId.filter(\.isNumber)
        let num = max(0, (Int(digits) ?? 1) - 1)
        return palette[num % palette.count]
    }
}

// MARK: - Gemini Notes Pane

private struct GeminiNotesPaneView: View {
    let session: RecordingSession
    let providerName: String
    let isSummarizing: Bool
    let onGenerate: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("Notes, Takeaways & Reminders (\(providerName))", systemImage: "sparkles")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                if let notes = session.geminiNotes, !notes.isEmpty {
                    Button("Copy Markdown") {
                        AutoPasteService.copyToClipboard(notes)
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(Color.primary.opacity(0.025))

            Divider()

            if isSummarizing {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Sending diarized transcript to \(providerName) CLI…")
                        .font(.system(size: 12.5, weight: .medium))
                    Text("Extracting takeaways, topic notes, action items & reminders")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let notes = session.geminiNotes, !notes.isEmpty {
                ScrollView {
                    StructuredMarkdownNotesView(markdown: notes)
                        .padding(18)
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text("No AI Notes Yet")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text("Tip: Rename speakers above (e.g. S01 → Mandar) first so \(providerName) attributes action items and takeaways by real name.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 320)
                    Button {
                        onGenerate()
                    } label: {
                        Label("Summarize with \(providerName) CLI", systemImage: "sparkles")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(session.plainText.isEmpty)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(20)
            }
        }
    }
}

private struct StructuredMarkdownNotesView: View {
    let markdown: String

    var body: some View {
        let lines = markdown.components(separatedBy: .newlines)
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, rawLine in
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line.isEmpty {
                    Spacer().frame(height: 3)
                } else if line.hasPrefix("## ") {
                    Text(String(line.dropFirst(3)))
                        .font(.system(size: 15, weight: .bold))
                        .padding(.top, 8)
                } else if line.hasPrefix("### ") {
                    Text(String(line.dropFirst(4)))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.9))
                        .padding(.top, 4)
                } else if line.hasPrefix("- [ ] ") || line.hasPrefix("* [ ] ") {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "square")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .padding(.top, 2)
                        inlineMarkdownText(String(line.dropFirst(6)))
                    }
                } else if line.hasPrefix("- [x] ") || line.hasPrefix("- [X] ") {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "checkmark.square.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.green)
                            .padding(.top, 2)
                        inlineMarkdownText(String(line.dropFirst(6)))
                    }
                } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                    HStack(alignment: .top, spacing: 8) {
                        Text("•")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.secondary)
                        inlineMarkdownText(String(line.dropFirst(2)))
                    }
                } else {
                    inlineMarkdownText(line)
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func inlineMarkdownText(_ content: String) -> some View {
        if let attributed = try? AttributedString(markdown: content) {
            Text(attributed)
                .font(.system(size: 13))
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(content)
                .font(.system(size: 13))
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct SegmentRowView: View {
    let segment: TranscriptSegmentRecord
    let displayName: String
    let speakerColor: Color

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .trailing, spacing: 4) {
                Text(displayName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(speakerColor)

                Text(segment.timeRangeLabel)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            .frame(width: 96, alignment: .trailing)

            Rectangle()
                .fill(speakerColor.opacity(0.45))
                .frame(width: 2)

            Text(segment.text)
                .font(.system(size: 13.5))
                .lineSpacing(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Preferences Sheet (General + Gemini CLI Prompt Tab)

struct PreferencesSheetView: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("YapLite Preferences")
                .font(.system(size: 16, weight: .semibold))

            TabView {
                generalSettingsTab
                    .tabItem {
                        Label("Capture & MOSS", systemImage: "waveform.badge.mic")
                    }

                geminiSettingsTab
                    .tabItem {
                        Label("AI CLI Notes", systemImage: "sparkles")
                    }
            }

            HStack {
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 580, height: 480)
    }

    private var generalSettingsTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Form {
                Picker("Global Shortcut:", selection: $viewModel.hotkeyPreset) {
                    ForEach(HotkeyPreset.allCases) { preset in
                        Text(preset.displayString).tag(preset)
                    }
                }

                Picker("When Transcription Finishes:", selection: $viewModel.pasteBehavior) {
                    ForEach(PasteBehavior.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }

                Picker("Audio Disk Storage:", selection: $viewModel.audioStoragePolicy) {
                    ForEach(AudioStoragePolicy.allCases) { policy in
                        Text(policy.title).tag(policy)
                    }
                }

                Picker("Unified Model Precision:", selection: $viewModel.mossPrecision) {
                    ForEach(MossPrecisionChoice.allCases) { p in
                        Text(p.title).tag(p)
                    }
                }

                Toggle("Show Floating Recording Pill", isOn: $viewModel.showFloatingHUD)

                Toggle("Enable Acoustic Echo Cancellation (for laptop speakers)", isOn: $viewModel.enableEchoCancellation)
            }
            .formStyle(.grouped)

            HStack {
                let trusted = AutoPasteService.isAccessibilityTrusted
                Image(systemName: trusted ? "checkmark.shield.fill" : "hand.raised.fill")
                    .foregroundStyle(trusted ? .green : .orange)
                Text(trusted ? "Accessibility granted (cursor auto-paste enabled)" : "Grant Accessibility if you want automatic Cmd+V paste at cursor")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
                if !trusted {
                    Button("Grant Access") {
                        AutoPasteService.promptForAccessibilityPermission()
                    }
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 6)
        }
        .padding(.top, 6)
    }

    private var geminiSettingsTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("CLI Engine:")
                    .font(.system(size: 12, weight: .medium))
                Picker("", selection: $viewModel.notesCLIProvider) {
                    ForEach(NotesCLIProvider.allCases) { p in
                        Text(p.title).tag(p)
                    }
                }
                .labelsHidden()
            }

            HStack(spacing: 8) {
                let cliPath = viewModel.resolvedNotesCLIPath
                Circle()
                    .fill(cliPath != nil ? Color.green : Color.red)
                    .frame(width: 8, height: 8)
                Text(cliPath != nil ? "Detected \(viewModel.notesCLIProvider.shortName) CLI: \(cliPath!)" : "\(viewModel.notesCLIProvider.shortName) CLI (`\(viewModel.notesCLIProvider.rawValue)`) not found")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if cliPath == nil && viewModel.notesCLIProvider == .antigravity {
                    Button("Copy Install Cmd") {
                        AutoPasteService.copyToClipboard(GeminiCLIService.agyInstallCommand)
                    }
                    .controlSize(.mini)
                }
            }

            Toggle("Auto-generate AI notes after recordings ≥ 30 seconds", isOn: $viewModel.autoGenerateGeminiNotes)
                .font(.system(size: 12.5))

            HStack(spacing: 8) {
                Text("Model Override (optional):")
                    .font(.system(size: 12))
                TextField("Leave blank for CLI default", text: $viewModel.geminiModelOverride)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
            }

            HStack {
                Text("Notes, Takeaways & Reminders Prompt:")
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Button("Reset to Default Prompt") {
                    viewModel.resetGeminiPromptToDefault()
                }
                .controlSize(.mini)
                .buttonStyle(.bordered)
            }

            TextEditor(text: $viewModel.geminiPrompt)
                .font(.system(size: 11.5, design: .monospaced))
                .padding(6)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
                )
        }
        .padding(10)
    }
}
