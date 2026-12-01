import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum DetailTabMode: String, CaseIterable, Identifiable {
    case transcript = "Transcript"
    case notes = "AI Notes"

    var id: String { rawValue }
}

private struct SpeakerTurnGroup: Identifiable {
    let id: UUID
    let speakerId: String
    let startTime: Double
    var segments: [TranscriptSegmentRecord]
}

struct TranscriptStudioView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var searchQuery: String = ""
    @State private var showingSettings: Bool = false
    @State private var detailTab: DetailTabMode = .transcript
    /// Default 1/3 table — 2/3 transcript split when a row is active.
    @State private var splitRatio: CGFloat = 0.34
    @State private var editingSpeakerKey: String? = nil
    @State private var speakerAliasDraft: String = ""
    @State private var copiedBadgeText: String? = nil

    /// Always sorted newest-first (`createdAt` descending).
    private var sortedFilteredSessions: [RecordingSession] {
        let ordered = viewModel.sessions.sorted { $0.createdAt > $1.createdAt }
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return ordered }
        return ordered.filter { session in
            session.title.localizedCaseInsensitiveContains(q)
                || session.plainText.localizedCaseInsensitiveContains(q)
                || session.compactDateTimeLabel.localizedCaseInsensitiveContains(q)
                || (session.geminiNotes?.localizedCaseInsensitiveContains(q) ?? false)
                || session.segments.contains(where: { $0.text.localizedCaseInsensitiveContains(q) })
        }
    }

    private var openSession: RecordingSession? {
        guard let id = viewModel.selectedSessionID else { return nil }
        return viewModel.sessions.first { $0.id == id }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let err = viewModel.errorMessage {
                errorBanner(err)
                Divider()
            }

            if viewModel.sessions.isEmpty {
                emptyStateView
            } else {
                GeometryReader { geo in
                    let isDrawerOpen = (openSession != nil)
                    let minTableW: CGFloat = 310
                    let minDetailW: CGFloat = 380
                    let clampedTableW = min(
                        max(minTableW, geo.size.width * splitRatio),
                        max(minTableW, geo.size.width - minDetailW)
                    )
                    let activeTableWidth = isDrawerOpen ? clampedTableW : geo.size.width

                    HStack(spacing: 0) {
                        mainTablePane(isCompact: isDrawerOpen)
                            .frame(width: activeTableWidth, height: geo.size.height)

                        if let session = openSession {
                            DraggableSplitDivider { deltaX in
                                let currentPx = geo.size.width * splitRatio
                                let updatedRatio = (currentPx + deltaX) / max(geo.size.width, 1)
                                splitRatio = min(0.68, max(0.28, updatedRatio))
                            }

                            detailDrawerPane(session)
                                .frame(
                                    width: max(0, geo.size.width - activeTableWidth - 7),
                                    height: geo.size.height
                                )
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                    .animation(.spring(response: 0.25, dampingFraction: 0.88), value: viewModel.selectedSessionID)
                }
            }
        }
        .searchable(text: $searchQuery, prompt: "Search transcripts & notes")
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
        .frame(minWidth: 920, minHeight: 540)
    }

    // MARK: - Main Compact Table (100% width idle, 1/3 width when row selected)

    private func mainTablePane(isCompact: Bool) -> some View {
        VStack(spacing: 0) {
            tableHeaderBar(isCompact: isCompact)
            Divider()

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(sortedFilteredSessions) { session in
                        let isSelected = (viewModel.selectedSessionID == session.id)
                        SessionTableRowView(
                            session: session,
                            isSelected: isSelected,
                            isCompact: isCompact,
                            isPlaying: viewModel.playingSessionID == session.id,
                            isSummarizing: viewModel.summarizingSessionIDs.contains(session.id),
                            providerShortName: viewModel.notesCLIProvider.shortName,
                            onSelectRow: {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.88)) {
                                    // Clicking back on the same row closes the right pane
                                    if viewModel.selectedSessionID == session.id {
                                        viewModel.selectedSessionID = nil
                                    } else {
                                        detailTab = .transcript
                                        viewModel.selectedSessionID = session.id
                                    }
                                }
                            },
                            onTogglePlay: {
                                viewModel.togglePlayback(for: session)
                            },
                            onTriggerAI: {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.88)) {
                                    viewModel.selectedSessionID = session.id
                                    detailTab = .notes
                                }
                                if session.geminiNotes == nil {
                                    viewModel.generateGeminiNotes(for: session.id)
                                }
                            },
                            onRegenerateAI: {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.88)) {
                                    viewModel.selectedSessionID = session.id
                                    detailTab = .notes
                                }
                                viewModel.generateGeminiNotes(for: session.id)
                            },
                            onCopyFeedback: { label in
                                showCopiedBadge(label)
                            },
                            onExportMarkdown: {
                                exportMarkdownBundle(for: session)
                            },
                            onRevealFinder: {
                                viewModel.revealAudioInFinder(for: session)
                            },
                            onDelete: {
                                viewModel.deleteSession(session)
                            }
                        )
                        Divider()
                            .opacity(0.45)
                    }
                }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func tableHeaderBar(isCompact: Bool) -> some View {
        HStack(spacing: isCompact ? 6 : 10) {
            Text("Date / Time")
                .frame(width: isCompact ? 94 : 108, alignment: .leading)

            Text("Source")
                .frame(width: isCompact ? 56 : 68, alignment: .leading)

            Text("Dur")
                .frame(width: isCompact ? 40 : 48, alignment: .trailing)

            if !isCompact {
                Text("Spk")
                    .frame(width: 44, alignment: .trailing)

                Text("Preview")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 8)
            } else {
                Spacer(minLength: 0)
            }

            Text("Actions")
                .frame(width: isCompact ? 68 : 78, alignment: .trailing)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, isCompact ? 10 : 14)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.03))
    }

    // MARK: - Right 2/3 Pane (Minimal Top Bar: Transcript | AI Notes + Copy Menu)

    private func detailDrawerPane(_ session: RecordingSession) -> some View {
        let isSummarizing = viewModel.summarizingSessionIDs.contains(session.id)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                Picker("", selection: $detailTab) {
                    ForEach(DetailTabMode.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 176)

                if let badge = copiedBadgeText {
                    Text(badge)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.green)
                        .transition(.opacity)
                }

                Spacer()

                if detailTab == .notes {
                    Button {
                        viewModel.generateGeminiNotes(for: session.id)
                    } label: {
                        if isSummarizing {
                            ProgressView().controlSize(.mini)
                        } else {
                            Label(session.geminiNotes == nil ? "Generate" : "Regenerate", systemImage: "sparkles")
                        }
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .disabled(isSummarizing || session.plainText.isEmpty)
                }

                Menu {
                    copyMenuActions(for: session)
                    Divider()
                    Button("Export Markdown File (.md)…") {
                        exportMarkdownBundle(for: session)
                    }
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(Color.primary.opacity(0.02))

            Divider()

            switch detailTab {
            case .transcript:
                compactTranscriptPane(session)
            case .notes:
                GeminiNotesPaneView(
                    session: session,
                    providerName: viewModel.notesCLIProvider.shortName,
                    isSummarizing: isSummarizing,
                    onGenerate: { viewModel.generateGeminiNotes(for: session.id) }
                )
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    @ViewBuilder
    private func copyMenuActions(for session: RecordingSession) -> some View {
        Button("Copy Transcript Only (Plain Text)") {
            AutoPasteService.copyToClipboard(session.plainText)
            showCopiedBadge("Copied plain transcript")
        }
        Button("Copy Transcript with Speakers") {
            AutoPasteService.copyToClipboard(session.formattedTranscript(includeTimestamps: false))
            showCopiedBadge("Copied speaker transcript")
        }
        Button("Copy Transcript with Timestamps") {
            AutoPasteService.copyToClipboard(session.formattedTranscript(includeTimestamps: true))
            showCopiedBadge("Copied timestamped transcript")
        }

        Divider()

        if let notes = session.geminiNotes, !notes.isEmpty {
            Button("Copy AI Notes Only (Markdown)") {
                AutoPasteService.copyToClipboard(notes)
                showCopiedBadge("Copied AI notes")
            }
            Button("Copy AI Notes + Transcript") {
                AutoPasteService.copyToClipboard(session.combinedNotesAndTranscript)
                showCopiedBadge("Copied notes + transcript")
            }
        } else {
            Button("Copy AI Notes Only (None Yet)") {}
                .disabled(true)
        }
    }

    // MARK: - Grouped Speaker Turns + Ultra-Compact Timestamps

    private func groupTurns(for session: RecordingSession) -> [SpeakerTurnGroup] {
        var groups: [SpeakerTurnGroup] = []
        for seg in session.segments {
            if let lastIdx = groups.indices.last,
               groups[lastIdx].speakerId == seg.speakerId {
                groups[lastIdx].segments.append(seg)
            } else {
                groups.append(
                    SpeakerTurnGroup(
                        id: seg.id,
                        speakerId: seg.speakerId,
                        startTime: seg.startTime,
                        segments: [seg]
                    )
                )
            }
        }
        return groups
    }

    private func compactTranscriptPane(_ session: RecordingSession) -> some View {
        let turns = groupTurns(for: session)
        return ScrollView {
            if turns.isEmpty {
                Text(session.plainText.isEmpty ? "No speech segments decoded." : session.plainText)
                    .font(.system(size: 13.5))
                    .lineSpacing(3.5)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(18)
            } else {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(turns) { turn in
                        let tint = Self.color(for: turn.speakerId)
                        let popKey = "\(turn.id.uuidString)-\(turn.speakerId)"

                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Button {
                                    speakerAliasDraft = session.speakerAliases[turn.speakerId] ?? ""
                                    editingSpeakerKey = popKey
                                } label: {
                                    HStack(spacing: 5) {
                                        Circle()
                                            .fill(tint)
                                            .frame(width: 6.5, height: 6.5)
                                        Text(session.displayName(for: turn.speakerId))
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(tint)
                                    }
                                }
                                .buttonStyle(.plain)
                                .help("Click to rename \(turn.speakerId)")
                                .popover(
                                    isPresented: Binding(
                                        get: { editingSpeakerKey == popKey },
                                        set: { if !$0 { editingSpeakerKey = nil } }
                                    )
                                ) {
                                    speakerRenamePopover(session: session, speakerId: turn.speakerId)
                                }

                                Text(TranscriptSegmentRecord.formatCompactTimestamp(turn.startTime))
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                            }

                            flowingTurnText(turn.segments)
                                .lineSpacing(3.5)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.leading, 10)
                                .overlay(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 1)
                                        .fill(tint.opacity(0.35))
                                        .frame(width: 2)
                                }
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
            }
        }
    }

    private func flowingTurnText(_ segments: [TranscriptSegmentRecord]) -> Text {
        var combined = Text("")
        for (idx, seg) in segments.enumerated() {
            if idx == 0 {
                combined = combined + Text(seg.text)
                    .font(.system(size: 13.5))
            } else {
                combined = combined
                    + Text("  \(seg.compactStartLabel) ")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(.secondary)
                    + Text(seg.text)
                        .font(.system(size: 13.5))
            }
        }
        return combined
    }

    private func speakerRenamePopover(session: RecordingSession, speakerId: String) -> some View {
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
                    editingSpeakerKey = nil
                }
            HStack {
                Button("Reset") {
                    viewModel.renameSpeaker(sessionID: session.id, speakerId: speakerId, newName: "")
                    editingSpeakerKey = nil
                }
                Spacer()
                Button("Save") {
                    viewModel.renameSpeaker(
                        sessionID: session.id,
                        speakerId: speakerId,
                        newName: speakerAliasDraft
                    )
                    editingSpeakerKey = nil
                }
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.small)
        }
        .padding(12)
    }

    private func showCopiedBadge(_ message: String) {
        withAnimation(.easeInOut(duration: 0.15)) {
            copiedBadgeText = "✓ \(message)"
        }
        Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if copiedBadgeText == "✓ \(message)" {
                withAnimation(.easeInOut(duration: 0.2)) {
                    copiedBadgeText = nil
                }
            }
        }
    }

    private func errorBanner(_ err: String) -> some View {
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
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.red.opacity(0.09))
    }

    private func exportMarkdownBundle(for session: RecordingSession) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType.plainText]
        let safeTitle = session.title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        panel.nameFieldStringValue = "\(safeTitle).md"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? (session.combinedNotesAndTranscript + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private var emptyStateView: some View {
        VStack(spacing: 12) {
            Image(systemName: "waveform.badge.mic")
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
            Text("No Recordings Yet")
                .font(.system(size: 16, weight: .semibold))
            Text("Press \(viewModel.hotkeyPreset.displayString) anywhere to capture System Audio + Mic (no BlackHole required),\ndiarize locally with MOSS, and generate structured takeaways & reminders with \(viewModel.notesCLIProvider.shortName) CLI.")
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

// MARK: - Single Compact Table Row

private struct SessionTableRowView: View {
    let session: RecordingSession
    let isSelected: Bool
    let isCompact: Bool
    let isPlaying: Bool
    let isSummarizing: Bool
    let providerShortName: String
    let onSelectRow: () -> Void
    let onTogglePlay: () -> Void
    let onTriggerAI: () -> Void
    let onRegenerateAI: () -> Void
    let onCopyFeedback: (String) -> Void
    let onExportMarkdown: () -> Void
    let onRevealFinder: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    private var speakerCountLabel: String {
        let count = max(1, session.uniqueSpeakers.count)
        return "\(count) spk"
    }

    private var sourceTint: Color {
        switch session.captureMode {
        case .systemAndMic:
            return .blue
        case .micOnly:
            return .orange
        case .systemOnly:
            return .cyan
        }
    }

    var body: some View {
        HStack(spacing: isCompact ? 6 : 10) {
            // 1. Compact DD-MM-YY HH:MM
            Text(session.compactDateTimeLabel)
                .font(.system(size: isCompact ? 11 : 12, weight: isSelected ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .frame(width: isCompact ? 94 : 108, alignment: .leading)

            // 2. [Source]
            Text(session.captureMode.compactBracketLabel)
                .font(.system(size: isCompact ? 10.5 : 11, weight: .medium, design: .monospaced))
                .foregroundStyle(isSelected ? .primary : sourceTint)
                .lineLimit(1)
                .frame(width: isCompact ? 56 : 68, alignment: .leading)

            // 3. Duration
            Text(TranscriptSegmentRecord.formatCompactTimestamp(session.durationSeconds))
                .font(.system(size: isCompact ? 11 : 12, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: isCompact ? 40 : 48, alignment: .trailing)

            // 4. Speakers + Preview (full-width mode)
            if !isCompact {
                Text(speakerCountLabel)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .trailing)

                Text(session.plainText.isEmpty ? session.title : session.plainText)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 8)
            } else {
                Spacer(minLength: 0)
            }

            // 5. Action Icons: Export/Copy, Play, AI
            HStack(spacing: isCompact ? 2 : 5) {
                exportMenuButton
                playIconButton
                aiIconButton
            }
            .frame(width: isCompact ? 68 : 78, alignment: .trailing)
        }
        .padding(.horizontal, isCompact ? 10 : 14)
        .padding(.vertical, 8.5)
        .background(rowBackground)
        .contentShape(Rectangle())
        .onTapGesture {
            onSelectRow()
        }
        .onHover { hovering in
            isHovered = hovering
        }
        .contextMenu {
            rowContextMenuItems
        }
    }

    private var rowBackground: Color {
        if isSelected {
            return Color.accentColor.opacity(0.18)
        }
        if isHovered {
            return Color.primary.opacity(0.045)
        }
        return Color.clear
    }

    private var exportMenuButton: some View {
        Menu {
            rowContextMenuItems
        } label: {
            Image(systemName: "square.and.arrow.up")
                .font(.system(size: 11.5, weight: .medium))
                .frame(width: 21, height: 22)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Copy / Export transcript or AI notes")
    }

    private var playIconButton: some View {
        let hasAudio = (session.audioFileName != nil)
        return Button {
            onTogglePlay()
        } label: {
            Image(systemName: isPlaying ? "stop.fill" : "play.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isPlaying ? Color.red : (hasAudio ? Color.primary : Color.secondary.opacity(0.35)))
                .frame(width: 21, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(isPlaying ? Color.red.opacity(0.14) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .disabled(!hasAudio)
        .help(hasAudio ? (isPlaying ? "Stop playback" : "Play recording") : "No saved audio file")
    }

    private var aiIconButton: some View {
        let hasNotes = (session.geminiNotes != nil)
        return Button {
            onTriggerAI()
        } label: {
            Group {
                if isSummarizing {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11.5, weight: hasNotes ? .semibold : .regular))
                        .foregroundStyle(hasNotes ? Color.teal : Color.secondary)
                }
            }
            .frame(width: 21, height: 22)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(hasNotes ? Color.teal.opacity(0.14) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .disabled(isSummarizing || session.plainText.isEmpty)
        .help(hasNotes ? "View AI Notes (\(providerShortName))" : "Summarize with \(providerShortName) CLI")
    }

    @ViewBuilder
    private var rowContextMenuItems: some View {
        Button("Copy Transcript Only (Plain Text)") {
            AutoPasteService.copyToClipboard(session.plainText)
            onCopyFeedback("Copied plain transcript")
        }
        Button("Copy Transcript with Speakers") {
            AutoPasteService.copyToClipboard(session.formattedTranscript(includeTimestamps: false))
            onCopyFeedback("Copied speaker transcript")
        }
        Button("Copy Transcript with Timestamps") {
            AutoPasteService.copyToClipboard(session.formattedTranscript(includeTimestamps: true))
            onCopyFeedback("Copied timestamped transcript")
        }
        if let notes = session.geminiNotes, !notes.isEmpty {
            Divider()
            Button("Copy AI Notes Only (Markdown)") {
                AutoPasteService.copyToClipboard(notes)
                onCopyFeedback("Copied AI notes")
            }
            Button("Copy AI Notes + Transcript") {
                AutoPasteService.copyToClipboard(session.combinedNotesAndTranscript)
                onCopyFeedback("Copied notes + transcript")
            }
        }
        Divider()
        Button("Export Markdown File (.md)…") {
            onExportMarkdown()
        }
        Button(session.geminiNotes == nil ? "Summarize with \(providerShortName) CLI" : "Regenerate AI Notes") {
            onRegenerateAI()
        }
        if session.audioFileName != nil {
            Button("Reveal Audio File in Finder") {
                onRevealFinder()
            }
        }
        Divider()
        Button("Delete Recording", role: .destructive) {
            onDelete()
        }
    }
}

// MARK: - Draggable Vertical Divider

private struct DraggableSplitDivider: View {
    let onDragDelta: (CGFloat) -> Void
    @State private var isHovering = false

    var body: some View {
        ZStack {
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(width: 1)

            Rectangle()
                .fill(isHovering ? Color.accentColor.opacity(0.25) : Color.clear)
                .frame(width: 7)
        }
        .frame(width: 7)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
            if hovering {
                NSCursor.resizeLeftRight.push()
            } else {
                NSCursor.pop()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { value in
                    onDragDelta(value.translation.width)
                }
        )
    }
}

// MARK: - AI Notes Pane

private struct GeminiNotesPaneView: View {
    let session: RecordingSession
    let providerName: String
    let isSummarizing: Bool
    let onGenerate: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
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
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text("No AI Notes Yet")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text("Tip: Click any speaker name in the Transcript tab (e.g. S01 → Mandar) first so \(providerName) attributes action items by real name.")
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

// MARK: - Preferences Sheet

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
