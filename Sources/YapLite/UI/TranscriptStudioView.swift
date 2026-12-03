import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum DetailTabMode: String, CaseIterable, Identifiable {
    case transcript = "Transcript"
    case notes = "Notes"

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
    @State private var detailTab: DetailTabMode = .transcript
    /// Default 1/3 table - 2/3 transcript split when a row is active.
    @State private var splitRatio: CGFloat = 0.35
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
                Rectangle()
                    .fill(YapTheme.hairline)
                    .frame(height: 1)
            }

            if viewModel.sessions.isEmpty {
                emptyStateView
            } else {
                GeometryReader { geo in
                    let isDrawerOpen = (openSession != nil)
                    let minTableW: CGFloat = 356
                    let minDetailW: CGFloat = 420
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
                                splitRatio = min(0.64, max(0.32, updatedRatio))
                            }

                            detailDrawerPane(session)
                                .frame(
                                    width: max(0, geo.size.width - activeTableWidth - 5),
                                    height: geo.size.height
                                )
                                .transition(.opacity)
                        }
                    }
                    .animation(.easeOut(duration: 0.18), value: viewModel.selectedSessionID)
                }
            }
        }
        .background(YapTheme.deepSurface)
        .searchable(text: $searchQuery, prompt: "Search")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    viewModel.toggleRecordingFromUI()
                } label: {
                    Label(
                        viewModel.isRecording ? "Stop (\(TranscriptSegmentRecord.formatCompactTimestamp(viewModel.recordingElapsed)))" : "Record",
                        systemImage: viewModel.isRecording ? "stop.fill" : "circle.fill"
                    )
                }
                .disabled(viewModel.isBusy)

                Button {
                    viewModel.importAndTranscribeFile()
                } label: {
                    Label("Import", systemImage: "waveform.badge.plus")
                }
                .disabled(viewModel.isBusy || viewModel.isRecording)

                Button {
                    viewModel.isShowingPreferences = true
                } label: {
                    Label("Preferences", systemImage: "slider.horizontal.3")
                }
            }
        }
        .sheet(isPresented: $viewModel.isShowingPreferences) {
            PreferencesSheetView(viewModel: viewModel)
        }
        .frame(minWidth: 960, minHeight: 560)
    }

    // MARK: - Main Compact Table (100% width idle, 1/3 width when row selected)

    private func mainTablePane(isCompact: Bool) -> some View {
        VStack(spacing: 0) {
            tableHeaderBar(isCompact: isCompact)

            Rectangle()
                .fill(YapTheme.hairline)
                .frame(height: 1)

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
                            canRunAI: viewModel.canRunAIFeatures,
                            providerShortName: viewModel.notesCLIProvider.shortName,
                            onSelectRow: {
                                withAnimation(.easeOut(duration: 0.18)) {
                                    // Clicking back on the active row closes the right pane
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
                                withAnimation(.easeOut(duration: 0.18)) {
                                    viewModel.selectedSessionID = session.id
                                    detailTab = .notes
                                }
                                if session.geminiNotes == nil && viewModel.canRunAIFeatures {
                                    viewModel.generateGeminiNotes(for: session.id)
                                }
                            },
                            onRegenerateAI: {
                                withAnimation(.easeOut(duration: 0.18)) {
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
                            onSpeakSession: {
                                let textToRead = (session.geminiNotes ?? "").isEmpty ? session.plainText : (session.geminiNotes ?? session.plainText)
                                viewModel.speakText(textToRead)
                            },
                            onRevealFinder: {
                                viewModel.revealAudioInFinder(for: session)
                            },
                            onDelete: {
                                viewModel.deleteSession(session)
                            }
                        )

                        Rectangle()
                            .fill(YapTheme.hairline)
                            .frame(height: 1)
                    }
                }
            }
        }
        .background(YapTheme.deepSurface)
    }

    private func tableHeaderBar(isCompact: Bool) -> some View {
        HStack(spacing: 8) {
            Text("Date / time")
                .frame(width: 104, alignment: .leading)

            Text("Source")
                .frame(width: 68, alignment: .leading)

            Text("Dur")
                .frame(width: 44, alignment: .trailing)

            if !isCompact {
                Text("Spk")
                    .frame(width: 48, alignment: .trailing)

                Text("Preview")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 12)
            } else {
                Spacer(minLength: 4)
            }

            Text("Actions")
                .frame(width: 76, alignment: .trailing)
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(YapTheme.inkMuted)
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(YapTheme.deepSurface)
    }

    // MARK: - Right 2/3 Reading Sheet (Quiet Top Bar + Line-by-Line Timestamped Transcript)

    private func detailDrawerPane(_ session: RecordingSession) -> some View {
        let isSummarizing = viewModel.summarizingSessionIDs.contains(session.id)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                QuietSegmentedPicker(
                    options: DetailTabMode.allCases,
                    selection: $detailTab,
                    title: \.rawValue
                )

                if let badge = copiedBadgeText {
                    Text(badge)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(YapTheme.positive)
                        .transition(.opacity)
                }

                Spacer(minLength: 8)

                if detailTab == .notes {
                    let activePrompt = viewModel.activePrompt(for: session)
                    let activeOutput = session.output(for: activePrompt.id, defaultPromptID: viewModel.defaultPromptID)
                    let allowsPrompts = viewModel.activePlanTier.allowsCustomPrompts
                    let canRunAI = viewModel.canRunAIFeatures

                    // Focusless Prompt Template Picker
                    Button {
                        guard viewModel.ensureCustomPromptsAllowedOrReport() else { return }
                        presentNativePromptMenu(
                            session: session,
                            templates: viewModel.promptTemplates,
                            activePromptID: activePrompt.id,
                            defaultPromptID: viewModel.defaultPromptID,
                            canRunAI: canRunAI,
                            onSelectPrompt: { chosenID in
                                viewModel.selectPrompt(for: session.id, promptID: chosenID)
                            },
                            onCreateFromExample: {
                                guard viewModel.ensureAICLIAllowedOrReport() else { return }
                                let created = viewModel.createCustomPrompt(name: "Custom Format", prompt: "")
                                viewModel.selectPrompt(for: session.id, promptID: created.id)
                                viewModel.preferencesSelectedTab = 1
                                viewModel.expandExampleBuilderInPreferences = true
                                viewModel.isShowingPreferences = true
                            },
                            onManagePrompts: {
                                viewModel.selectedPreferencesPromptID = activePrompt.id
                                viewModel.preferencesSelectedTab = 1
                                viewModel.expandExampleBuilderInPreferences = false
                                viewModel.isShowingPreferences = true
                            }
                        )
                    } label: {
                        HStack(spacing: 6) {
                            if !allowsPrompts {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(YapTheme.inkMuted)
                            }
                            Text(activePrompt.name)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(YapTheme.inkMuted)
                        }
                        .foregroundStyle(allowsPrompts ? YapTheme.inkPrimary : YapTheme.inkMuted)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(YapTheme.card)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(YapTheme.controlBorder, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .help(allowsPrompts ? "Choose prompt template" : "Free Account unlocks custom prompt management")

                    if canRunAI {
                        Button {
                            viewModel.generateGeminiNotes(for: session.id, promptID: activePrompt.id)
                        } label: {
                            HStack(spacing: 6) {
                                if isSummarizing {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: activeOutput == nil ? "play.fill" : "arrow.clockwise")
                                        .font(.system(size: 10.5, weight: .medium))
                                }
                                Text(activeOutput == nil ? "Generate" : "Regenerate")
                                    .font(.system(size: 12, weight: .medium))
                            }
                            .foregroundStyle(YapTheme.inkPrimary)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(YapTheme.card)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(YapTheme.controlBorder, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                        .disabled(isSummarizing || session.plainText.isEmpty)
                    } else {
                        Button {
                            viewModel.openLicensePreferences()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 9.5))
                                Text("Unlock Pro")
                                    .font(.system(size: 12, weight: .medium))
                            }
                            .foregroundStyle(YapTheme.ember)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(YapTheme.ember.opacity(0.10))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(YapTheme.ember.opacity(0.35), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                    }
                }

                // Listen / Stop TTS Button
                Button {
                    if viewModel.isSpeaking || viewModel.isPreparingTTS {
                        viewModel.stopSpeaking()
                    } else {
                        let activePrompt = viewModel.activePrompt(for: session)
                        let notesText = session.output(for: activePrompt.id, defaultPromptID: viewModel.defaultPromptID)
                        let textToRead = (detailTab == .notes && !(notesText ?? "").isEmpty)
                            ? (notesText ?? "")
                            : session.plainText
                        viewModel.speakText(textToRead)
                    }
                } label: {
                    HStack(spacing: 6) {
                        if viewModel.isPreparingTTS {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: viewModel.isSpeaking ? "stop.fill" : "speaker.wave.2")
                                .font(.system(size: 11, weight: .regular))
                        }
                        Text((viewModel.isSpeaking || viewModel.isPreparingTTS) ? "Stop" : "Listen")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(viewModel.isSpeaking ? YapTheme.ember : YapTheme.inkPrimary)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(YapTheme.card)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(viewModel.isSpeaking ? YapTheme.ember.opacity(0.45) : YapTheme.controlBorder, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .disabled(session.plainText.isEmpty && (session.geminiNotes ?? "").isEmpty)

                // Compact Copy Button (uses native NSMenu so AppKit never draws an NSPopUpButton focus ring)
                Button {
                    presentNativeExportMenu(
                        session: session,
                        providerShortName: viewModel.notesCLIProvider.shortName,
                        canRunAI: viewModel.canRunAIFeatures,
                        includeRowManagementActions: false,
                        onCopyFeedback: { showCopiedBadge($0) },
                        onRegenerateAI: { viewModel.generateGeminiNotes(for: session.id) },
                        onExportMarkdown: { exportMarkdownBundle(for: session) },
                        onRevealFinder: { viewModel.revealAudioInFinder(for: session) },
                        onDelete: { viewModel.deleteSession(session) }
                    )
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 11.5, weight: .regular))
                        Text("Copy")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(YapTheme.inkPrimary)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(YapTheme.card)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(YapTheme.controlBorder, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
            }
            .padding(.horizontal, 20)
            .frame(height: 44)
            .background(YapTheme.canvas)

            Rectangle()
                .fill(YapTheme.hairline)
                .frame(height: 1)

            switch detailTab {
            case .transcript:
                lineByLineTranscriptSheet(session)
            case .notes:
                let activePrompt = viewModel.activePrompt(for: session)
                let activeOutput = session.output(for: activePrompt.id, defaultPromptID: viewModel.defaultPromptID)
                GeminiNotesPaneView(
                    session: session,
                    promptName: activePrompt.name,
                    displayedOutput: activeOutput,
                    providerName: viewModel.notesCLIProvider.shortName,
                    isSummarizing: isSummarizing,
                    tier: viewModel.activePlanTier,
                    onGenerate: {
                        viewModel.generateGeminiNotes(for: session.id, promptID: activePrompt.id)
                    },
                    onCreateFromExample: {
                        guard viewModel.ensureAICLIAllowedOrReport() else { return }
                        let created = viewModel.createCustomPrompt(name: "Custom Format", prompt: "")
                        viewModel.selectPrompt(for: session.id, promptID: created.id)
                        viewModel.preferencesSelectedTab = 1
                        viewModel.expandExampleBuilderInPreferences = true
                        viewModel.isShowingPreferences = true
                    },
                    onCopyPromptWithTranscript: {
                        let combined = "\(activePrompt.prompt.trimmingCharacters(in: .whitespacesAndNewlines))\n\n---\n\n\(session.formattedTranscript(includeTimestamps: true))"
                        AutoPasteService.copyToClipboard(combined)
                        showCopiedBadge("Copied prompt + transcript")
                    },
                    onUnlockLicense: {
                        viewModel.openLicensePreferences()
                    }
                )
            }
        }
        .background(YapTheme.canvas)
    }

    @ViewBuilder
    private func copyMenuActions(for session: RecordingSession) -> some View {
        Button("Copy transcript only") {
            AutoPasteService.copyToClipboard(session.plainText)
            showCopiedBadge("Copied transcript")
        }
        Button("Copy transcript with speakers") {
            AutoPasteService.copyToClipboard(session.formattedTranscript(includeTimestamps: false))
            showCopiedBadge("Copied with speakers")
        }
        Button("Copy transcript with timestamps") {
            AutoPasteService.copyToClipboard(session.formattedTranscript(includeTimestamps: true))
            showCopiedBadge("Copied with timestamps")
        }

        Divider()

        if let notes = session.geminiNotes, !notes.isEmpty {
            Button("Copy notes only") {
                AutoPasteService.copyToClipboard(notes)
                showCopiedBadge("Copied notes")
            }
            Button("Copy notes and transcript") {
                AutoPasteService.copyToClipboard(session.combinedNotesAndTranscript)
                showCopiedBadge("Copied notes + transcript")
            }
        } else {
            Button("Copy notes only (none yet)") {}
                .disabled(true)
        }
    }

    // MARK: - Grouped Speaker Turns with One Timestamp Per New Line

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

    private func lineByLineTranscriptSheet(_ session: RecordingSession) -> some View {
        let turns = groupTurns(for: session)
        return ScrollView {
            if turns.isEmpty {
                Text(session.plainText.isEmpty ? "No speech segments decoded" : session.plainText)
                    .font(YapTheme.Font.reading)
                    .foregroundStyle(YapTheme.inkPrimary)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(24)
            } else {
                LazyVStack(alignment: .leading, spacing: 20) {
                    ForEach(turns) { turn in
                        let speakerTint = YapTheme.speakerColor(for: turn.speakerId)
                        let popKey = "\(turn.id.uuidString)-\(turn.speakerId)"

                        VStack(alignment: .leading, spacing: 8) {
                            // Speaker header (click to rename)
                            Button {
                                speakerAliasDraft = session.speakerAliases[turn.speakerId] ?? ""
                                editingSpeakerKey = popKey
                            } label: {
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(speakerTint)
                                        .frame(width: 6, height: 6)
                                    Text(session.displayName(for: turn.speakerId))
                                        .font(YapTheme.Font.cardTitle)
                                        .foregroundStyle(speakerTint)
                                    if session.speakerAliases[turn.speakerId] != nil {
                                        Text(turn.speakerId)
                                            .font(YapTheme.Font.mono)
                                            .foregroundStyle(YapTheme.inkMuted)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .focusEffectDisabled()
                            .help("Rename \(turn.speakerId)")
                            .popover(
                                isPresented: Binding(
                                    get: { editingSpeakerKey == popKey },
                                    set: { if !$0 { editingSpeakerKey = nil } }
                                )
                            ) {
                                speakerRenamePopover(session: session, speakerId: turn.speakerId)
                            }

                            // Each timestamped utterance sits on its own clean aligned row
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(turn.segments) { segment in
                                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                                        Text(segment.compactStartLabel)
                                            .font(YapTheme.Font.mono)
                                            .monospacedDigit()
                                            .foregroundStyle(YapTheme.inkMuted)
                                            .frame(width: 40, alignment: .trailing)

                                        Text(segment.text)
                                            .font(YapTheme.Font.reading)
                                            .foregroundStyle(YapTheme.inkPrimary)
                                            .lineSpacing(4)
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .contextMenu {
                                        Button("Speak selection") {
                                            Task { @MainActor in
                                                if case .text(let sel) = await SelectedTextGrabber.grabSelectedText() {
                                                    viewModel.speakText(sel)
                                                } else {
                                                    viewModel.speakText(segment.text)
                                                }
                                            }
                                        }
                                        if viewModel.isSpeaking || viewModel.isPreparingTTS {
                                            Button("Stop speaking") {
                                                viewModel.stopSpeaking()
                                            }
                                        }
                                        Divider()
                                        Button("Copy line") {
                                            AutoPasteService.copyToClipboard(segment.text)
                                            showCopiedBadge("Copied line")
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
            }
        }
    }

    private func speakerRenamePopover(session: RecordingSession, speakerId: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Rename \(speakerId)")
                .font(.system(size: 12, weight: .medium))
            TextField("Speaker name", text: $speakerAliasDraft)
                .textFieldStyle(.roundedBorder)
                .frame(width: 192)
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
        withAnimation(.easeOut(duration: 0.14)) {
            copiedBadgeText = message
        }
        Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if copiedBadgeText == message {
                withAnimation(.easeOut(duration: 0.18)) {
                    copiedBadgeText = nil
                }
            }
        }
    }

    private func errorBanner(_ err: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(YapTheme.danger)
            Text(err)
                .font(.system(size: 12))
                .foregroundStyle(YapTheme.inkPrimary)
            Spacer()
            Button("Dismiss") {
                viewModel.errorMessage = nil
            }
            .controlSize(.mini)
        }
        .padding(.horizontal, 16)
        .frame(height: 36)
        .background(YapTheme.danger.opacity(0.10))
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
            Image(systemName: "waveform")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(YapTheme.inkMuted)
            Text("No recordings yet")
                .font(YapTheme.Font.hero)
                .foregroundStyle(YapTheme.inkPrimary)
            Text("Press \(viewModel.hotkeyPreset.displayString) anywhere to capture system audio and microphone locally")
                .font(YapTheme.Font.body)
                .foregroundStyle(YapTheme.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            HStack(spacing: 8) {
                Button {
                    viewModel.toggleRecordingFromUI()
                } label: {
                    Text("Start recording")
                        .font(YapTheme.Font.cardTitle)
                        .foregroundStyle(YapTheme.primaryButtonInk)
                        .padding(.horizontal, 16)
                        .frame(height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(YapTheme.primaryButtonFill)
                        )
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()

                Button {
                    viewModel.isShowingPreferences = true
                } label: {
                    Text("Preferences")
                        .font(YapTheme.Font.body)
                        .foregroundStyle(YapTheme.inkPrimary)
                        .padding(.horizontal, 16)
                        .frame(height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(YapTheme.card)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(YapTheme.controlBorder, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(YapTheme.deepSurface)
    }
}

// MARK: - Single Compact Table Row (36pt grid height, uniform icons, quiet ramp)

private struct SessionTableRowView: View {
    let session: RecordingSession
    let isSelected: Bool
    let isCompact: Bool
    let isPlaying: Bool
    let isSummarizing: Bool
    let canRunAI: Bool
    let providerShortName: String
    let onSelectRow: () -> Void
    let onTogglePlay: () -> Void
    let onTriggerAI: () -> Void
    let onRegenerateAI: () -> Void
    let onCopyFeedback: (String) -> Void
    let onExportMarkdown: () -> Void
    let onSpeakSession: () -> Void
    let onRevealFinder: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    private var speakerCountLabel: String {
        let count = max(1, session.uniqueSpeakers.count)
        return "\(count) spk"
    }

    var body: some View {
        HStack(spacing: 8) {
            // 1. Date / Time (never clips: 104pt fits 14 mono chars cleanly)
            Text(session.compactDateTimeLabel)
                .font(.system(size: 12, weight: isSelected ? .medium : .regular, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(YapTheme.inkPrimary)
                .lineLimit(1)
                .frame(width: 104, alignment: .leading)

            // 2. [Source] (quiet uniform mono track tag, never clips at 68pt)
            Text(session.captureMode.compactBracketLabel)
                .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                .foregroundStyle(isSelected ? YapTheme.inkPrimary : YapTheme.inkSecondary)
                .lineLimit(1)
                .frame(width: 68, alignment: .leading)

            // 3. Duration
            Text(TranscriptSegmentRecord.formatCompactTimestamp(session.durationSeconds))
                .font(.system(size: 12, weight: .regular, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(YapTheme.inkSecondary)
                .lineLimit(1)
                .frame(width: 44, alignment: .trailing)

            // 4. Speakers + Preview (full-width mode)
            if !isCompact {
                Text(speakerCountLabel)
                    .font(YapTheme.Font.caption)
                    .foregroundStyle(YapTheme.inkMuted)
                    .frame(width: 48, alignment: .trailing)

                Text(session.plainText.isEmpty ? session.title : session.plainText)
                    .font(YapTheme.Font.body)
                    .foregroundStyle(YapTheme.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 12)
            } else {
                Spacer(minLength: 4)
            }

            // 5. Uniform 24x24 Row Action Icons: Export, Play, Notes
            HStack(spacing: 2) {
                exportMenuButton
                playIconButton
                notesIconButton
            }
            .frame(width: 76, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(rowBackground)
        .overlay(alignment: .leading) {
            if isSelected {
                Rectangle()
                    .fill(YapTheme.ember)
                    .frame(width: 2)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            onSelectRow()
        }
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .contextMenu {
            rowContextMenuItems
        }
    }

    private var rowBackground: Color {
        if isSelected {
            return YapTheme.raised
        }
        if isHovered {
            return YapTheme.hover
        }
        return Color.clear
    }

    private var exportMenuButton: some View {
        Button {
            presentNativeExportMenu(
                session: session,
                providerShortName: providerShortName,
                canRunAI: canRunAI,
                includeRowManagementActions: true,
                onCopyFeedback: onCopyFeedback,
                onRegenerateAI: onRegenerateAI,
                onExportMarkdown: onExportMarkdown,
                onRevealFinder: onRevealFinder,
                onDelete: onDelete
            )
        } label: {
            Image(systemName: "square.and.arrow.up")
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(YapTheme.inkMuted)
                .frame(width: 24, height: 24)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help("Copy or export")
    }

    private var playIconButton: some View {
        let hasAudio = (session.audioFileName != nil)
        return Button {
            onTogglePlay()
        } label: {
            Image(systemName: isPlaying ? "stop.fill" : "play.fill")
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(
                    isPlaying
                        ? YapTheme.ember
                        : (hasAudio ? YapTheme.inkSecondary : YapTheme.inkMuted.opacity(0.3))
                )
                .frame(width: 24, height: 24)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .disabled(!hasAudio)
        .help(hasAudio ? (isPlaying ? "Stop playback" : "Play audio") : "No audio file saved")
    }

    private var notesIconButton: some View {
        let hasNotes = session.hasAnyAIOutput
        return Button {
            onTriggerAI()
        } label: {
            ZStack(alignment: .topTrailing) {
                if isSummarizing {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 24, height: 24)
                } else {
                    Image(systemName: (!hasNotes && !canRunAI) ? "lock" : "doc.text")
                        .font(.system(size: (!hasNotes && !canRunAI) ? 11.5 : 12.5, weight: .regular))
                        .foregroundStyle(hasNotes ? YapTheme.inkPrimary : YapTheme.inkMuted)
                        .frame(width: 24, height: 24)

                    if hasNotes {
                        Circle()
                            .fill(YapTheme.ember)
                            .frame(width: 5, height: 5)
                            .offset(x: -3, y: 4)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .disabled(isSummarizing || session.plainText.isEmpty)
        .help(hasNotes ? "Open notes" : (canRunAI ? "Summarize with \(providerShortName)" : "Notes (Lifetime Pro)"))
    }

    @ViewBuilder
    private var rowContextMenuItems: some View {
        Button("Copy transcript only") {
            AutoPasteService.copyToClipboard(session.plainText)
            onCopyFeedback("Copied transcript")
        }
        Button("Copy transcript with speakers") {
            AutoPasteService.copyToClipboard(session.formattedTranscript(includeTimestamps: false))
            onCopyFeedback("Copied with speakers")
        }
        Button("Copy transcript with timestamps") {
            AutoPasteService.copyToClipboard(session.formattedTranscript(includeTimestamps: true))
            onCopyFeedback("Copied with timestamps")
        }
        if let notes = session.geminiNotes, !notes.isEmpty {
            Divider()
            Button("Copy notes only") {
                AutoPasteService.copyToClipboard(notes)
                onCopyFeedback("Copied notes")
            }
            Button("Copy notes and transcript") {
                AutoPasteService.copyToClipboard(session.combinedNotesAndTranscript)
                onCopyFeedback("Copied notes + transcript")
            }
        }
        Divider()
        Button("Read aloud") {
            onSpeakSession()
        }
        Button("Export Markdown file") {
            onExportMarkdown()
        }
        Button(
            session.geminiNotes == nil
                ? (canRunAI ? "Summarize with \(providerShortName)" : "Summarize with \(providerShortName) (Pro)")
                : (canRunAI ? "Regenerate notes" : "Regenerate notes (Pro)")
        ) {
            onRegenerateAI()
        }
        .disabled(!canRunAI)
        if session.audioFileName != nil {
            Button("Reveal audio file in Finder") {
                onRevealFinder()
            }
        }
        Divider()
        Button("Delete recording", role: .destructive) {
            onDelete()
        }
    }
}

// MARK: - Native Focusless Action Menu Helper

private final class ClosureMenuActionTarget: NSObject {
    static let shared = ClosureMenuActionTarget()
    var handlers: [Int: () -> Void] = [:]
    private var nextTag = 1

    func makeItem(title: String, enabled: Bool = true, action: @escaping () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: enabled ? #selector(invoke(_:)) : nil, keyEquivalent: "")
        if enabled {
            let tag = nextTag
            nextTag += 1
            handlers[tag] = action
            item.tag = tag
            item.target = self
        } else {
            item.isEnabled = false
        }
        return item
    }

    @objc private func invoke(_ sender: NSMenuItem) {
        let handler = handlers[sender.tag]
        handlers.removeAll()
        handler?()
    }
}

@MainActor
private func presentNativeExportMenu(
    session: RecordingSession,
    providerShortName: String,
    canRunAI: Bool,
    includeRowManagementActions: Bool,
    onCopyFeedback: @escaping (String) -> Void,
    onRegenerateAI: @escaping () -> Void,
    onExportMarkdown: @escaping () -> Void,
    onRevealFinder: @escaping () -> Void,
    onDelete: @escaping () -> Void
) {
    let target = ClosureMenuActionTarget.shared
    target.handlers.removeAll()
    let menu = NSMenu()
    menu.autoenablesItems = false

    menu.addItem(target.makeItem(title: "Copy transcript only") {
        AutoPasteService.copyToClipboard(session.plainText)
        onCopyFeedback("Copied transcript")
    })
    menu.addItem(target.makeItem(title: "Copy transcript with speakers") {
        AutoPasteService.copyToClipboard(session.formattedTranscript(includeTimestamps: false))
        onCopyFeedback("Copied with speakers")
    })
    menu.addItem(target.makeItem(title: "Copy transcript with timestamps") {
        AutoPasteService.copyToClipboard(session.formattedTranscript(includeTimestamps: true))
        onCopyFeedback("Copied with timestamps")
    })

    menu.addItem(.separator())

    if let notes = session.geminiNotes, !notes.isEmpty {
        menu.addItem(target.makeItem(title: "Copy notes only") {
            AutoPasteService.copyToClipboard(notes)
            onCopyFeedback("Copied notes")
        })
        menu.addItem(target.makeItem(title: "Copy notes and transcript") {
            AutoPasteService.copyToClipboard(session.combinedNotesAndTranscript)
            onCopyFeedback("Copied notes + transcript")
        })
    } else {
        menu.addItem(target.makeItem(title: "Copy notes only (none yet)", enabled: false) {})
    }

    menu.addItem(.separator())

    menu.addItem(target.makeItem(title: "Export Markdown file") {
        onExportMarkdown()
    })

    if includeRowManagementActions {
        let aiTitle = session.geminiNotes == nil
            ? (canRunAI ? "Summarize with \(providerShortName)" : "Summarize with \(providerShortName) (Pro)")
            : (canRunAI ? "Regenerate notes" : "Regenerate notes (Pro)")
        menu.addItem(target.makeItem(title: aiTitle, enabled: canRunAI) {
            onRegenerateAI()
        })

        if session.audioFileName != nil {
            menu.addItem(target.makeItem(title: "Reveal audio file in Finder") {
                onRevealFinder()
            })
        }

        menu.addItem(.separator())

        menu.addItem(target.makeItem(title: "Delete recording") {
            onDelete()
        })
    }

    menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
}

@MainActor
private func presentNativePromptMenu(
    session: RecordingSession,
    templates: [PromptTemplate],
    activePromptID: String,
    defaultPromptID: String,
    canRunAI: Bool,
    onSelectPrompt: @escaping (String) -> Void,
    onCreateFromExample: @escaping () -> Void,
    onManagePrompts: @escaping () -> Void
) {
    let target = ClosureMenuActionTarget.shared
    target.handlers.removeAll()
    let menu = NSMenu()
    menu.autoenablesItems = false

    for template in templates {
        let hasSaved = session.output(for: template.id, defaultPromptID: defaultPromptID) != nil
        let label = hasSaved ? "\(template.name)  ·  Saved" : template.name
        let item = target.makeItem(title: label) {
            onSelectPrompt(template.id)
        }
        if template.id == activePromptID {
            item.state = .on
        }
        menu.addItem(item)
    }

    menu.addItem(.separator())

    menu.addItem(target.makeItem(
        title: canRunAI ? "New prompt from example…" : "New prompt from example… (Pro)",
        enabled: canRunAI
    ) {
        onCreateFromExample()
    })
    menu.addItem(target.makeItem(title: "Manage prompts…") {
        onManagePrompts()
    })

    menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
}

// MARK: - Draggable Hairline Divider

private struct DraggableSplitDivider: View {
    let onDragDelta: (CGFloat) -> Void
    @State private var isHovering = false

    var body: some View {
        ZStack {
            Rectangle()
                .fill(isHovering ? YapTheme.ember.opacity(0.6) : YapTheme.hairline)
                .frame(width: 1)
        }
        .frame(width: 5)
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

// MARK: - Notes Sheet

private struct GeminiNotesPaneView: View {
    let session: RecordingSession
    let promptName: String
    let displayedOutput: String?
    let providerName: String
    let isSummarizing: Bool
    let tier: PlanTier
    let onGenerate: () -> Void
    let onCreateFromExample: () -> Void
    let onCopyPromptWithTranscript: () -> Void
    let onUnlockLicense: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isSummarizing {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Running \"\(promptName)\" via \(providerName)")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(YapTheme.inkPrimary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let notes = displayedOutput, !notes.isEmpty {
                ScrollView {
                    StructuredMarkdownNotesView(markdown: notes)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 20)
                        .contextMenu {
                            Button("Speak selection") {
                                Task { @MainActor in
                                    if case .text(let sel) = await SelectedTextGrabber.grabSelectedText() {
                                        NotificationCenter.default.post(name: .ooBriefSpeakText, object: sel)
                                    } else {
                                        NotificationCenter.default.post(name: .ooBriefSpeakText, object: notes)
                                    }
                                }
                            }
                        }
                }
            } else if tier.allowsAICLI {
                VStack(spacing: 12) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(YapTheme.inkMuted)
                    Text("No \"\(promptName)\" output yet")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(YapTheme.inkPrimary)
                    Text("Run \"\(promptName)\" on this transcript, or switch templates above")
                        .font(.system(size: 12.5))
                        .foregroundStyle(YapTheme.inkSecondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 340)

                    Button {
                        onGenerate()
                    } label: {
                        Text("Run \"\(promptName)\"")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(YapTheme.primaryButtonInk)
                            .padding(.horizontal, 14)
                            .frame(height: 32)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(YapTheme.primaryButtonFill)
                            )
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .disabled(session.plainText.isEmpty)
                    .padding(.top, 4)

                    Button {
                        onCreateFromExample()
                    } label: {
                        Text("Create format from example…")
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(YapTheme.inkMuted)
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(YapTheme.inkMuted)
                    Text("Works with your subscription on Lifetime Pro")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(YapTheme.inkPrimary)
                    Text(
                        tier.allowsCustomPrompts
                            ? "Unlock Lifetime Pro to run Gemini, Codex, or Claude directly, or copy your template with this transcript."
                            : "Register a Free Account for custom prompts, or unlock Lifetime Pro for Gemini, Codex, and Claude."
                    )
                    .font(.system(size: 12.5))
                    .foregroundStyle(YapTheme.inkSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)

                    Button {
                        onUnlockLicense()
                    } label: {
                        Text(tier.allowsCustomPrompts ? "Unlock Lifetime Pro" : "View Plans")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 14)
                            .frame(height: 32)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(YapTheme.ember)
                            )
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .padding(.top, 4)

                    if tier.allowsCustomPrompts && !session.plainText.isEmpty {
                        Button {
                            onCopyPromptWithTranscript()
                        } label: {
                            Text("Copy \"\(promptName)\" + transcript")
                                .font(.system(size: 12, weight: .regular))
                                .foregroundStyle(YapTheme.inkSecondary)
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                        .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
            }
        }
    }
}

private struct StructuredMarkdownNotesView: View {
    let markdown: String

    var body: some View {
        let lines = markdown.components(separatedBy: .newlines)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, rawLine in
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line.isEmpty {
                    Spacer().frame(height: 4)
                } else if line.hasPrefix("## ") {
                    Text(String(line.dropFirst(3)))
                        .font(YapTheme.Font.subheading)
                        .foregroundStyle(YapTheme.inkPrimary)
                        .padding(.top, 8)
                } else if line.hasPrefix("### ") {
                    Text(String(line.dropFirst(4)))
                        .font(YapTheme.Font.cardTitle)
                        .foregroundStyle(YapTheme.inkSecondary)
                        .padding(.top, 4)
                } else if line.hasPrefix("- [ ] ") || line.hasPrefix("* [ ] ") {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "square")
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(YapTheme.ember)
                        inlineMarkdownText(String(line.dropFirst(6)))
                    }
                } else if line.hasPrefix("- [x] ") || line.hasPrefix("- [X] ") {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "checkmark.square.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(YapTheme.positive)
                        inlineMarkdownText(String(line.dropFirst(6)))
                    }
                } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("–")
                            .font(.system(size: 13, weight: .regular, design: .monospaced))
                            .foregroundStyle(YapTheme.inkMuted)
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
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(YapTheme.inkPrimary)
                .lineSpacing(4)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(content)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(YapTheme.inkPrimary)
                .lineSpacing(4)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Preferences Sheet

struct PreferencesSheetView: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var exampleSampleText: String = ""
    @State private var showExampleBuilder: Bool = false
    @State private var serialInputDraft: String = ""
    @State private var freePassEmailDraft: String = ""
    @State private var licenseStatusFeedback: String? = nil
    @State private var licenseFeedbackIsPositive: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Preferences")
                .font(YapTheme.Font.title)

            TabView(selection: $viewModel.preferencesSelectedTab) {
                generalSettingsTab
                    .tabItem {
                        Label("Capture & model", systemImage: "waveform")
                    }
                    .tag(0)

                promptsAndCLISettingsTab
                    .tabItem {
                        Label("Prompts & AI", systemImage: "doc.text")
                    }
                    .tag(1)

                licenseSettingsTab
                    .tabItem {
                        Label("License", systemImage: "key")
                    }
                    .tag(2)
            }

            if let err = viewModel.errorMessage {
                Text(err)
                    .font(.system(size: 11.5))
                    .foregroundStyle(YapTheme.danger)
                    .lineLimit(2)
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
        .frame(width: 780, height: 620)
        .onAppear {
            if viewModel.expandExampleBuilderInPreferences {
                showExampleBuilder = true
                viewModel.expandExampleBuilderInPreferences = false
            }
        }
    }

    private var generalSettingsTab: some View {
        let allowsSystem = viewModel.activePlanTier.allowsSystemAudio
        return VStack(alignment: .leading, spacing: 12) {
            Form {
                Section("Capture & Transcription") {
                    Picker("Audio source", selection: $viewModel.captureMode) {
                        ForEach(CaptureSourceMode.allCases) { mode in
                            let locked = mode.usesSystemAudio && !allowsSystem
                            Text(locked ? "\(mode.title) (Free Account)" : mode.title)
                                .tag(mode)
                                .disabled(locked)
                        }
                    }

                    if !allowsSystem {
                        LabeledContent("System sound capture") {
                            Button("Register Free") {
                                viewModel.preferencesSelectedTab = 2
                            }
                            .controlSize(.small)
                        }
                    }

                    Picker("Record shortcut", selection: $viewModel.hotkeyPreset) {
                        ForEach(HotkeyPreset.allCases) { preset in
                            Text(preset.displayString).tag(preset)
                        }
                    }

                    Picker("After transcription", selection: $viewModel.pasteBehavior) {
                        ForEach(PasteBehavior.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }

                    Picker("Audio storage", selection: $viewModel.audioStoragePolicy) {
                        ForEach(AudioStoragePolicy.allCases) { policy in
                            Text(policy.title).tag(policy)
                        }
                    }

                    Picker("Model precision", selection: $viewModel.mossPrecision) {
                        ForEach(MossPrecisionChoice.allCases) { p in
                            Text(p.title).tag(p)
                        }
                    }

                    Toggle("Show floating pill", isOn: $viewModel.showFloatingHUD)

                    Toggle("Echo cancellation", isOn: $viewModel.enableEchoCancellation)

                    Toggle("Automatic updates", isOn: $viewModel.autoCheckUpdates)
                }

                Section {
                    Picker("Speak selection shortcut", selection: $viewModel.speakHotkeyPreset) {
                        ForEach(SpeakHotkeyPreset.allCases) { preset in
                            Text(preset.displayString).tag(preset)
                        }
                    }

                    LabeledContent("Voice") {
                        HStack(spacing: 8) {
                            Picker("", selection: $viewModel.ttsVoice) {
                                ForEach(TTSVoicePreset.allCases) { v in
                                    Text(v.title).tag(v)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 205)

                            Button((viewModel.isSpeaking || viewModel.isPreparingTTS) ? "Stop" : "Preview") {
                                if viewModel.isSpeaking || viewModel.isPreparingTTS {
                                    viewModel.stopSpeaking()
                                } else {
                                    viewModel.speakText("Hi, this is \(viewModel.ttsVoice.shortName) speaking locally in crisp forty-four kilohertz studio audio.")
                                }
                            }
                            .controlSize(.small)
                        }
                    }

                    Picker("Speed", selection: $viewModel.ttsSpeed) {
                        ForEach(TTSSpeedChoice.allCases) { s in
                            Text(s.title).tag(s)
                        }
                    }
                } header: {
                    HStack(spacing: 6) {
                        Text("Read Aloud (Supertonic 44.1 kHz)")
                        Spacer()
                        Circle()
                            .fill(viewModel.isTTSWarmInRAM ? YapTheme.positive : YapTheme.ember)
                            .frame(width: 6, height: 6)
                        Text(viewModel.isTTSWarmInRAM ? "Ready" : "Loading…")
                            .font(YapTheme.Font.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
        }
        .padding(.top, 4)
    }

    private var selectedTemplateIndex: Int? {
        viewModel.promptTemplates.firstIndex(where: { $0.id == viewModel.selectedPreferencesPromptID })
    }

    private var promptsAndCLISettingsTab: some View {
        let canManagePrompts = viewModel.activePlanTier.allowsCustomPrompts
        let canRunAI = viewModel.activePlanTier.allowsAICLI

        return VStack(alignment: .leading, spacing: 10) {
            // Compact AI Provider Configuration Strip (Lifetime Pro)
            VStack(alignment: .leading, spacing: 8) {
                if !canRunAI {
                    HStack(spacing: 6) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(YapTheme.ember)
                        Text("Works with your subscription · Lifetime Pro")
                            .font(YapTheme.Font.captionMedium)
                            .foregroundStyle(YapTheme.inkSecondary)
                        Spacer()
                        Button("Unlock Pro") {
                            viewModel.preferencesSelectedTab = 2
                        }
                        .controlSize(.mini)
                    }
                }

                Group {
                    HStack(spacing: 12) {
                        Text("AI subscription")
                            .font(YapTheme.Font.cardTitle)
                        Picker("", selection: $viewModel.notesCLIProvider) {
                            ForEach(NotesCLIProvider.allCases) { p in
                                Text(p.title).tag(p)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 260)

                        Spacer()

                        Text("Model")
                            .font(YapTheme.Font.controlRegular)
                            .foregroundStyle(.secondary)
                        TextField("Default", text: $viewModel.geminiModelOverride)
                            .textFieldStyle(.roundedBorder)
                            .font(viewModel.geminiModelOverride.isEmpty ? YapTheme.Font.body : YapTheme.Font.mono)
                            .frame(width: 140)
                    }

                    HStack(spacing: 8) {
                        let cliPath = viewModel.resolvedNotesCLIPath
                        Circle()
                            .fill(cliPath != nil ? YapTheme.positive : YapTheme.danger)
                            .frame(width: 7, height: 7)
                        Text(cliPath != nil ? "Ready" : "Not installed")
                            .font(YapTheme.Font.caption)
                            .foregroundStyle(.secondary)

                        if cliPath == nil && viewModel.notesCLIProvider == .antigravity {
                            Button("Copy install command") {
                                AutoPasteService.copyToClipboard(GeminiCLIService.agyInstallCommand)
                            }
                            .controlSize(.mini)
                        }

                        Spacer()

                        Toggle("Auto-run", isOn: $viewModel.autoGenerateGeminiNotes)
                            .font(YapTheme.Font.controlRegular)
                    }
                }
                .disabled(!canRunAI)
                .opacity(canRunAI ? 1.0 : 0.45)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(YapTheme.controlBorder, lineWidth: 1)
            )

            if !canManagePrompts {
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(YapTheme.inkMuted)
                    Text("Custom prompt management · Free Account ($0)")
                        .font(YapTheme.Font.captionMedium)
                        .foregroundStyle(YapTheme.inkSecondary)
                    Spacer()
                    Button("Register Free") {
                        viewModel.preferencesSelectedTab = 2
                    }
                    .controlSize(.mini)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(YapTheme.controlBorder, lineWidth: 1)
                )
            }

            // Split Prompt Library + Editor
            HStack(alignment: .top, spacing: 12) {
                // Left Sidebar: Saved Prompts
                VStack(alignment: .leading, spacing: 8) {
                    Text("Templates")
                        .font(YapTheme.Font.captionMedium)
                        .foregroundStyle(.secondary)

                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(viewModel.promptTemplates) { template in
                                let isSelected = (template.id == viewModel.selectedPreferencesPromptID)
                                let isDefault = (template.id == viewModel.defaultPromptID)

                                Button {
                                    viewModel.selectedPreferencesPromptID = template.id
                                } label: {
                                    HStack(spacing: 6) {
                                        Text(template.name)
                                            .font(.system(size: 12.5, weight: isSelected ? .medium : .regular))
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                        if isDefault {
                                            Text("Default")
                                                .font(.system(size: 10, weight: .medium))
                                                .foregroundStyle(YapTheme.ember)
                                        }
                                    }
                                    .padding(.horizontal, 8)
                                    .frame(height: 28)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(isSelected ? YapTheme.raised : Color.clear)
                                    )
                                }
                                .buttonStyle(.plain)
                                .focusEffectDisabled()
                            }
                        }
                    }
                    .padding(6)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(YapTheme.controlBorder, lineWidth: 1)
                    )

                    HStack(spacing: 6) {
                        Button {
                            guard viewModel.ensureAICLIAllowedOrReport() else { return }
                            _ = viewModel.createCustomPrompt(name: "Custom Format", prompt: "")
                            exampleSampleText = ""
                            showExampleBuilder = true
                        } label: {
                            Label("From Example", systemImage: canRunAI ? "doc.badge.plus" : "lock.fill")
                                .font(YapTheme.Font.captionMedium)
                        }
                        .controlSize(.small)
                        .disabled(!canRunAI)
                        .help(canRunAI ? "Generate prompt from an example" : "Requires Lifetime Pro")

                        Button {
                            guard viewModel.ensureCustomPromptsAllowedOrReport() else { return }
                            _ = viewModel.createCustomPrompt(
                                name: "New Prompt",
                                prompt: "Convert the provided transcript into structured Markdown notes:\n\n"
                            )
                            showExampleBuilder = false
                        } label: {
                            Image(systemName: "plus")
                                .font(YapTheme.Font.captionMedium)
                        }
                        .controlSize(.small)
                        .disabled(!canManagePrompts)
                        .help(canManagePrompts ? "New prompt" : "Requires Free Account")
                    }
                }
                .frame(width: 196)

                // Right Column: Selected Prompt Editor + Example-to-Prompt Generator
                if let idx = selectedTemplateIndex {
                    let template = viewModel.promptTemplates[idx]
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            if template.isBuiltIn {
                                Text(template.name)
                                    .font(.system(size: 13.5, weight: .medium))
                            } else {
                                TextField(
                                    "Template name",
                                    text: Binding(
                                        get: { viewModel.promptTemplates[idx].name },
                                        set: { viewModel.updatePrompt(id: template.id, name: $0) }
                                    )
                                )
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(maxWidth: 200)
                                .disabled(!canManagePrompts)
                            }

                            Spacer()

                            Button(showExampleBuilder ? "Close" : "From example…") {
                                guard viewModel.ensureAICLIAllowedOrReport() else { return }
                                withAnimation(.easeOut(duration: 0.16)) {
                                    showExampleBuilder.toggle()
                                }
                            }
                            .controlSize(.small)
                            .disabled(!canRunAI)

                            if viewModel.defaultPromptID != template.id {
                                Button("Set default") {
                                    viewModel.defaultPromptID = template.id
                                }
                                .controlSize(.small)
                                .disabled(!canManagePrompts)
                            }

                            if template.isBuiltIn {
                                Button("Reset") {
                                    viewModel.resetBuiltInPrompt(id: template.id)
                                }
                                .controlSize(.small)
                                .disabled(!canManagePrompts)
                            } else {
                                Button("Delete", role: .destructive) {
                                    viewModel.deleteCustomPrompt(id: template.id)
                                }
                                .controlSize(.small)
                                .disabled(!canManagePrompts)
                            }
                        }

                        if showExampleBuilder && canRunAI {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("Paste an example")
                                        .font(YapTheme.Font.captionMedium)
                                    Spacer()
                                    Button {
                                        viewModel.generatePromptFromExample(
                                            exampleOutput: exampleSampleText,
                                            targetPromptID: template.id
                                        ) {
                                            withAnimation(.easeOut(duration: 0.16)) {
                                                showExampleBuilder = false
                                            }
                                        }
                                    } label: {
                                        HStack(spacing: 6) {
                                            if viewModel.isSynthesizingPrompt {
                                                ProgressView().controlSize(.mini)
                                                Text("Generating…")
                                            } else {
                                                Text("Generate")
                                            }
                                        }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                    .disabled(
                                        viewModel.isSynthesizingPrompt
                                            || exampleSampleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    )
                                }

                                TextEditor(text: $exampleSampleText)
                                    .font(YapTheme.Font.mono)
                                    .frame(height: 110)
                                    .padding(6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6)
                                            .strokeBorder(YapTheme.ember.opacity(0.45), lineWidth: 1)
                                    )
                            }
                            .padding(10)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(YapTheme.card)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(YapTheme.controlBorder, lineWidth: 1)
                            )
                        }

                        Text("Instructions")
                            .font(YapTheme.Font.captionMedium)
                            .foregroundStyle(.secondary)

                        TextEditor(
                            text: Binding(
                                get: { viewModel.promptTemplates[idx].prompt },
                                set: { viewModel.updatePrompt(id: template.id, prompt: $0) }
                            )
                        )
                        .font(.system(size: 11.5, design: .monospaced))
                        .padding(8)
                        .disabled(!canManagePrompts)
                        .opacity(canManagePrompts ? 1.0 : 0.55)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(YapTheme.controlBorder, lineWidth: 1)
                        )
                    }
                }
            }
        }
        .padding(10)
    }

    private func describeAppliedLicense(_ info: VerifiedLicenseInfo) -> String {
        switch info.tier {
        case .freeAccount:
            return "✓ Free Account active (\(info.subject)) · 50 meetings/mo, 1 hr each"
        case .lifetimePro:
            return "✓ Lifetime Pro active (\(info.subject)) · Unlimited meetings & AI Briefs"
        case .starter:
            return "✓ Starter active"
        }
    }

    private func applyEnteredLicenseKey(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        viewModel.activateLicenseAsync(input: trimmed) { result in
            switch result {
            case .success(let info):
                serialInputDraft = ""
                licenseFeedbackIsPositive = true
                licenseStatusFeedback = describeAppliedLicense(info)
            case .failure(let err):
                licenseFeedbackIsPositive = false
                licenseStatusFeedback = err.localizedDescription
            }
        }
    }

    private func vaultCheckBullet(_ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text("✓")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(YapTheme.ember)
            Text(text)
                .font(YapTheme.Font.caption)
                .foregroundStyle(YapTheme.inkPrimary.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func vaultTierPill(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
                Capsule()
                    .fill(tint.opacity(0.12))
            )
            .overlay(
                Capsule()
                    .strokeBorder(tint.opacity(0.35), lineWidth: 1)
            )
    }

    private enum BrandIconSVG {
        static let gemini = makeTemplateImage(path: "M11.04 19.32Q12 21.51 12 24q0-2.49.93-4.68.96-2.19 2.58-3.81t3.81-2.55Q21.51 12 24 12q-2.49 0-4.68-.93a12.3 12.3 0 0 1-3.81-2.58 12.3 12.3 0 0 1-2.58-3.81Q12 2.49 12 0q0 2.49-.96 4.68-.93 2.19-2.55 3.81a12.3 12.3 0 0 1-3.81 2.58Q2.49 12 0 12q2.49 0 4.68.96 2.19.93 3.81 2.55t2.55 3.81")
        static let codex = makeTemplateImage(path: "M22.282 9.821a6 6 0 0 0-.516-4.91a6.05 6.05 0 0 0-6.51-2.9A6.065 6.065 0 0 0 4.981 4.18a6 6 0 0 0-3.998 2.9a6.05 6.05 0 0 0 .743 7.097a5.98 5.98 0 0 0 .51 4.911a6.05 6.05 0 0 0 6.515 2.9A6 6 0 0 0 13.26 24a6.06 6.06 0 0 0 5.772-4.206a6 6 0 0 0 3.997-2.9a6.06 6.06 0 0 0-.747-7.073M13.26 22.43a4.48 4.48 0 0 1-2.876-1.04l.141-.081l4.779-2.758a.8.8 0 0 0 .392-.681v-6.737l2.02 1.168a.07.07 0 0 1 .038.052v5.583a4.504 4.504 0 0 1-4.494 4.494M3.6 18.304a4.47 4.47 0 0 1-.535-3.014l.142.085l4.783 2.759a.77.77 0 0 0 .78 0l5.843-3.369v2.332a.08.08 0 0 1-.033.062L9.74 19.95a4.5 4.5 0 0 1-6.14-1.646M2.34 7.896a4.5 4.5 0 0 1 2.366-1.973V11.6a.77.77 0 0 0 .388.677l5.815 3.354l-2.02 1.168a.08.08 0 0 1-.071 0l-4.83-2.786A4.504 4.504 0 0 1 2.34 7.872zm16.597 3.855l-5.833-3.387L15.119 7.2a.08.08 0 0 1 .071 0l4.83 2.791a4.494 4.494 0 0 1-.676 8.105v-5.678a.79.79 0 0 0-.407-.667m2.01-3.023l-.141-.085l-4.774-2.782a.78.78 0 0 0-.785 0L9.409 9.23V6.897a.07.07 0 0 1 .028-.061l4.83-2.787a4.5 4.5 0 0 1 6.68 4.66zm-12.64 4.135l-2.02-1.164a.08.08 0 0 1-.038-.057V6.075a4.5 4.5 0 0 1 7.375-3.453l-.142.08L8.704 5.46a.8.8 0 0 0-.393.681zm1.097-2.365l2.602-1.5l2.607 1.5v2.999l-2.597 1.5l-2.607-1.5Z")
        static let claude = makeTemplateImage(path: "m4.714 15.956l4.718-2.648l.079-.23l-.08-.128h-.23l-.79-.048l-2.695-.073l-2.337-.097l-2.265-.122l-.57-.121l-.535-.704l.055-.353l.48-.321l.685.06l1.518.104l2.277.157l1.651.098l2.447.255h.389l.054-.158l-.133-.097l-.103-.098l-2.356-1.596l-2.55-1.688l-1.336-.972l-.722-.491L2 6.223l-.158-1.008l.656-.722l.88.06l.224.061l.893.686l1.906 1.476l2.49 1.833l.364.304l.146-.104l.018-.072l-.164-.274l-1.354-2.446l-1.445-2.49l-.644-1.032l-.17-.619a3 3 0 0 1-.103-.729L6.287.133L6.7 0l.995.134l.42.364l.619 1.415L9.735 4.14l1.555 3.03l.455.898l.243.832l.09.255h.159V9.01l.127-1.706l.237-2.095l.23-2.695l.08-.76l.376-.91l.747-.492l.583.28l.48.685l-.067.444l-.286 1.851l-.558 2.903l-.365 1.942h.213l.243-.242l.983-1.306l1.652-2.064l.728-.82l.85-.904l.547-.431h1.032l.759 1.129l-.34 1.166l-1.063 1.347l-.88 1.142l-1.263 1.7l-.79 1.36l.074.11l.188-.02l2.853-.606l1.542-.28l1.84-.315l.832.388l.09.395l-.327.807l-1.967.486l-2.307.462l-3.436.813l-.043.03l.049.061l1.548.146l.662.036h1.62l3.018.225l.79.522l.473.638l-.08.485l-1.213.62l-1.64-.389l-3.825-.91l-1.31-.329h-.183v.11l1.093 1.068l2.003 1.81l2.508 2.33l.127.578l-.321.455l-.34-.049l-2.204-1.657l-.85-.747l-1.925-1.62h-.127v.17l.443.649l2.343 3.521l.122 1.08l-.17.353l-.607.213l-.668-.122l-1.372-1.924l-1.415-2.168l-1.141-1.943l-.14.08l-.674 7.254l-.316.37l-.728.28l-.607-.461l-.322-.747l.322-1.476l.388-1.924l.316-1.53l.285-1.9l.17-.632l-.012-.042l-.14.018l-1.432 1.967l-2.18 2.945l-1.724 1.845l-.413.164l-.716-.37l.066-.662l.401-.589l2.386-3.036l1.439-1.882l.929-1.086l-.006-.158h-.055L4.138 18.56l-1.13.146l-.485-.456l.06-.746l.231-.243l1.907-1.312Z")

        private static func makeTemplateImage(path: String) -> NSImage? {
            let svg = "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24' width='24' height='24'><path fill='black' d='\(path)'/></svg>"
            guard let img = NSImage(data: Data(svg.utf8)) else { return nil }
            img.isTemplate = true
            return img
        }
    }

    private func aiIconBadge(_ image: NSImage?, fallbackSymbol: String, tooltip: String) -> some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .renderingMode(.template)
                    .scaledToFit()
                    .frame(width: 13, height: 13)
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: 11, weight: .medium))
            }
        }
        .foregroundStyle(YapTheme.inkPrimary)
        .frame(width: 26, height: 26)
        .background(
            Circle()
                .fill(YapTheme.deepSurface)
        )
        .overlay(
            Circle()
                .strokeBorder(YapTheme.controlBorder, lineWidth: 1)
        )
        .help(tooltip)
        .accessibilityLabel(tooltip)
    }

    private var licenseSettingsTab: some View {
        let tier = viewModel.activePlanTier
        return VStack(alignment: .leading, spacing: 12) {
            // 3-Column Vertical Vault Pricing Grid (mirrors onlyoffline.org/oobrief)
            HStack(alignment: .top, spacing: 12) {
                // Column 1: 01 · Starter
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("01 · STARTER")
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(1.1)
                            .foregroundStyle(YapTheme.inkMuted)
                        Spacer()
                        if tier == .starter {
                            vaultTierPill("ACTIVE", tint: YapTheme.ember)
                        }
                    }

                    Text("$0")
                        .font(.system(size: 30, weight: .light, design: .serif))
                        .foregroundStyle(YapTheme.inkPrimary)

                    Text("No email · No account")
                        .font(YapTheme.Font.caption)
                        .foregroundStyle(YapTheme.inkMuted)
                        .padding(.bottom, 2)

                    VStack(alignment: .leading, spacing: 7) {
                        vaultCheckBullet("**30 min** per meeting")
                        vaultCheckBullet("**2 meetings / week**")
                        vaultCheckBullet("Local speaker transcripts")
                        vaultCheckBullet("Markdown export")
                    }

                    Spacer(minLength: 8)

                    Text("Used: \(viewModel.meetingsUsedThisWeek)/2 this week")
                        .font(YapTheme.Font.caption)
                        .foregroundStyle(YapTheme.inkMuted)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(YapTheme.deepSurface)
                        )
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(YapTheme.card)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(tier == .starter ? YapTheme.inkPrimary.opacity(0.28) : YapTheme.controlBorder, lineWidth: 1)
                )

                // Column 2: 02 · Free Account
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("02 · FREE ACCOUNT")
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(1.1)
                            .foregroundStyle(YapTheme.inkMuted)
                        Spacer()
                        if tier == .freeAccount {
                            vaultTierPill("ACTIVE", tint: YapTheme.positive)
                        }
                    }

                    Text("$0")
                        .font(.system(size: 30, weight: .light, design: .serif))
                        .foregroundStyle(YapTheme.inkPrimary)

                    Text("1 Mac · Key sent to inbox")
                        .font(YapTheme.Font.caption)
                        .foregroundStyle(YapTheme.inkMuted)
                        .padding(.bottom, 2)

                    VStack(alignment: .leading, spacing: 7) {
                        vaultCheckBullet("**1 hour** per meeting")
                        vaultCheckBullet("**50 meetings / month**")
                        vaultCheckBullet("System sound capture")
                        vaultCheckBullet("Custom prompt management")
                    }

                    Spacer(minLength: 8)

                    if tier == .freeAccount {
                        VStack(spacing: 3) {
                            if let sub = viewModel.verifiedLicense?.subject {
                                Text(sub)
                                    .font(YapTheme.Font.captionMedium)
                                    .foregroundStyle(YapTheme.positive)
                                    .lineLimit(1)
                            }
                            Text("Used: \(viewModel.meetingsUsedThisMonth)/50 this month")
                                .font(YapTheme.Font.caption)
                                .foregroundStyle(YapTheme.inkMuted)
                        }
                        .frame(maxWidth: .infinity)
                    } else if tier == .starter {
                        VStack(spacing: 6) {
                            TextField("you@example.com", text: $freePassEmailDraft)
                                .textFieldStyle(.roundedBorder)
                                .font(YapTheme.Font.controlRegular)

                            Button {
                                viewModel.requestFreeEmailPass(email: freePassEmailDraft) { result in
                                    switch result {
                                    case .success(let message):
                                        licenseFeedbackIsPositive = true
                                        licenseStatusFeedback = message
                                        freePassEmailDraft = ""
                                    case .failure(let err):
                                        licenseFeedbackIsPositive = false
                                        licenseStatusFeedback = err.localizedDescription
                                    }
                                }
                            } label: {
                                Group {
                                    if viewModel.isRequestingFreePass {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Text("EMAIL ME FREE KEY")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .tracking(0.8)
                                    }
                                }
                                .foregroundStyle(YapTheme.primaryButtonInk)
                                .frame(maxWidth: .infinity)
                                .frame(height: 30)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(YapTheme.primaryButtonFill)
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(
                                viewModel.isRequestingFreePass
                                    || freePassEmailDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            )
                            .opacity(freePassEmailDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.55 : 1.0)
                        }
                    } else {
                        Text("Superseded by Lifetime Pro")
                            .font(YapTheme.Font.caption)
                            .foregroundStyle(YapTheme.inkMuted)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .frame(height: 30)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(YapTheme.card)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(tier == .freeAccount ? YapTheme.positive.opacity(0.45) : YapTheme.controlBorder, lineWidth: 1)
                )

                // Column 3: 03 · Lifetime Pro
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("03 · LIFETIME PRO")
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(1.1)
                            .foregroundStyle(YapTheme.inkMuted)
                        Spacer()
                        if tier == .lifetimePro {
                            vaultTierPill("ACTIVE", tint: YapTheme.positive)
                        } else {
                            vaultTierPill("EARLY SUPPORTER", tint: YapTheme.ember)
                        }
                    }

                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text("$12")
                            .font(.system(size: 30, weight: .light, design: .serif))
                            .foregroundStyle(YapTheme.inkPrimary)
                        Text("+ tax")
                            .font(YapTheme.Font.caption)
                            .foregroundStyle(YapTheme.inkMuted)
                    }

                    Text("1 Mac · Free for life")
                        .font(YapTheme.Font.caption)
                        .foregroundStyle(YapTheme.inkMuted)
                        .padding(.bottom, 2)

                    VStack(alignment: .leading, spacing: 7) {
                        vaultCheckBullet("**Everything in Free +**")
                        vaultCheckBullet("**Unlimited** meetings")
                        vaultCheckBullet("**Unlimited** time")
                        vaultCheckBullet("Works with your subscription")
                        HStack(spacing: 6) {
                            aiIconBadge(BrandIconSVG.gemini, fallbackSymbol: "sparkles", tooltip: "Gemini")
                            aiIconBadge(BrandIconSVG.codex, fallbackSymbol: "cpu", tooltip: "Codex")
                            aiIconBadge(BrandIconSVG.claude, fallbackSymbol: "sun.max", tooltip: "Claude")
                        }
                        .padding(.leading, 18)
                    }

                    Spacer(minLength: 8)

                    if tier == .lifetimePro {
                        Text(viewModel.verifiedLicense.map { "Unlocked · \($0.subject)" } ?? "Unlocked on this Mac")
                            .font(YapTheme.Font.captionMedium)
                            .foregroundStyle(YapTheme.positive)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .frame(height: 30)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(YapTheme.positive.opacity(0.10))
                            )
                    } else {
                        Button {
                            NSWorkspace.shared.open(LicenseManager.purchasePortalURL)
                        } label: {
                            Text("BUY LIFETIME PRO →")
                                .font(.system(size: 10.5, weight: .semibold))
                                .tracking(0.8)
                                .foregroundStyle(Color.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 30)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(YapTheme.ember)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(YapTheme.card)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(tier == .lifetimePro ? YapTheme.positive.opacity(0.5) : YapTheme.ember.opacity(0.45), lineWidth: 1)
                )
            }

            // Compact Universal License Key Bar Underneath
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("License Key")
                        .font(YapTheme.Font.cardTitle)

                    TextField("Paste Free Account or Lifetime Pro key", text: $serialInputDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(serialInputDraft.isEmpty ? YapTheme.Font.body : YapTheme.Font.mono)
                        .onChange(of: serialInputDraft) { _, newValue in
                            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty, !viewModel.isActivatingLicense else { return }
                            if LicenseManager.isCompleteActivationCode(trimmed) || (try? LicenseManager.verify(input: trimmed)) != nil {
                                applyEnteredLicenseKey(trimmed)
                            }
                        }

                    Button {
                        applyEnteredLicenseKey(serialInputDraft)
                    } label: {
                        if viewModel.isActivatingLicense {
                            ProgressView().controlSize(.mini)
                        } else {
                            Text("Apply Key")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        viewModel.isActivatingLicense
                            || serialInputDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )

                    if viewModel.verifiedLicense != nil {
                        Button("Remove Key", role: .destructive) {
                            viewModel.deactivateLicense()
                            licenseStatusFeedback = nil
                        }
                        .controlSize(.small)
                    }
                }

                if let feedback = licenseStatusFeedback {
                    Text(feedback)
                        .font(YapTheme.Font.captionMedium)
                        .foregroundStyle(licenseFeedbackIsPositive ? YapTheme.positive : YapTheme.danger)
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(YapTheme.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(YapTheme.controlBorder, lineWidth: 1)
            )

            // App Version & Update Checker Bar
            HStack(spacing: 10) {
                Text("OO Brief v\(UpdateChecker.currentVersion)")
                    .font(YapTheme.Font.caption)
                    .foregroundStyle(.secondary)

                if let update = viewModel.availableUpdate {
                    Button("Download Update v\(update.version)…") {
                        NSWorkspace.shared.open(update.downloadURL)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                } else {
                    Button {
                        viewModel.checkForAppUpdates(manual: true)
                    } label: {
                        if viewModel.isCheckingForUpdates {
                            ProgressView().controlSize(.mini)
                        } else {
                            Text("Check for updates")
                        }
                    }
                    .controlSize(.small)
                    .disabled(viewModel.isCheckingForUpdates)
                }

                if let updateMsg = viewModel.updateCheckFeedback {
                    Text(updateMsg)
                        .font(YapTheme.Font.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()
            }
        }
        .padding(.vertical, 6)
        .onAppear {
            viewModel.refreshQuotaCounters()
        }
    }
}
