import AppKit
import SwiftUI

struct MenuBarPopoverView: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerSection

            recordHeroButton

            if viewModel.isRecording {
                liveMetersSection
            }

            if let progress = viewModel.modelProgress, viewModel.isBusy {
                VStack(alignment: .leading, spacing: 5) {
                    ProgressView(value: min(max(progress, 0), 1))
                        .controlSize(.small)
                    Text(viewModel.statusHeadline)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
            }

            if let banner = viewModel.permissionBanner {
                warningCard(text: banner) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }

            if let err = viewModel.errorMessage {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(err)
                        .font(.system(size: 11))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button {
                        viewModel.errorMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .buttonStyle(.plain)
                }
                .padding(9)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.red.opacity(0.10)))
            }

            Divider()

            sourceModeSelector

            modelStatusRow

            if let latest = viewModel.sessions.first {
                Divider()
                latestTranscriptCard(latest)
            }

            Divider()

            footerActions
        }
        .padding(14)
        .frame(width: 348)
    }

    // MARK: - Sections

    private var headerSection: some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform.badge.mic")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 1) {
                Text("YapLite")
                    .font(.system(size: 13.5, weight: .semibold))
                Text("Local System Audio + Unified MOSS Diarizer")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Text(viewModel.hotkeyPreset.displayString)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.primary.opacity(0.07))
                )
                .help("Global shortcut: Tap to latch recording, or Hold to push-to-talk")
        }
    }

    private var recordHeroButton: some View {
        HStack(spacing: 8) {
            Button {
                viewModel.toggleRecordingFromUI()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: viewModel.isRecording ? "stop.circle.fill" : "record.circle")
                        .font(.system(size: 16, weight: .semibold))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(recordButtonTitle)
                            .font(.system(size: 13, weight: .semibold))
                        Text(recordButtonSubtitle)
                            .font(.system(size: 10.5))
                            .opacity(0.85)
                    }
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity)
                .foregroundStyle(viewModel.isRecording ? Color.white : Color.primary)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(viewModel.isRecording ? Color.red : Color.accentColor.opacity(0.15))
                )
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isBusy)

            if viewModel.isRecording {
                Button {
                    viewModel.cancelRecording()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 13))
                        .frame(width: 34, height: 42)
                        .background(
                            RoundedRectangle(cornerRadius: 9)
                                .fill(Color.primary.opacity(0.07))
                        )
                }
                .buttonStyle(.plain)
                .help("Discard current recording")
            }
        }
    }

    private var recordButtonTitle: String {
        if viewModel.isRecording {
            return "Stop & Transcribe (\(TranscriptSegmentRecord.formatTimestamp(viewModel.recordingElapsed)))"
        }
        if viewModel.isBusy {
            return "Working…"
        }
        return "Start Recording"
    }

    private var recordButtonSubtitle: String {
        if viewModel.isRecording {
            if viewModel.backgroundChunksDone > 0 {
                return "\(viewModel.backgroundChunksDone) 30m window\(viewModel.backgroundChunksDone == 1 ? "" : "s") already transcribed"
            }
            return "Streaming to \(viewModel.audioStoragePolicy == .ramOnly ? "RAM" : (viewModel.audioStoragePolicy == .compressedM4A ? ".m4a" : ".wav")) • 10h+ rolling ready"
        }
        return "Tap \(viewModel.hotkeyPreset.displayString) to latch, or hold to talk"
    }

    private var liveMetersSection: some View {
        VStack(spacing: 6) {
            if viewModel.captureMode.usesMicrophone {
                LevelMeterRow(label: "Mic", level: viewModel.micLevel, tint: .orange)
            }
            if viewModel.captureMode.usesSystemAudio {
                LevelMeterRow(label: "System", level: viewModel.systemLevel, tint: .cyan)
            }
        }
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
    }

    private var sourceModeSelector: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Audio Capture Source")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            ForEach(CaptureSourceMode.allCases) { mode in
                let selected = viewModel.captureMode == mode
                Button {
                    if !viewModel.isRecording {
                        viewModel.captureMode = mode
                    }
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: mode.symbolName)
                            .font(.system(size: 12.5, weight: .medium))
                            .frame(width: 18)
                            .foregroundStyle(selected ? Color.accentColor : .secondary)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(mode.title)
                                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                            Text(mode.subtitle)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 7)
                            .fill(selected ? Color.accentColor.opacity(0.11) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isRecording)
            }
        }
    }

    private var modelStatusRow: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(viewModel.isModelWarmInRAM ? Color.green : (viewModel.isModelCached ? Color.blue : Color.orange))
                .frame(width: 8, height: 8)

            VStack(alignment: .leading, spacing: 1) {
                Text("MOSS-Transcribe-Diarize 0.9B (\(viewModel.mossPrecision.rawValue.uppercased()))")
                    .font(.system(size: 11.5, weight: .medium))
                Text(modelStatusSubtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if !viewModel.isModelWarmInRAM && !viewModel.isBusy && !viewModel.isRecording {
                Button(viewModel.isModelCached ? "Load" : "Download") {
                    viewModel.preloadModelNow()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }
        }
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
    }

    private var modelStatusSubtitle: String {
        if viewModel.isModelWarmInRAM {
            return "Warm on Apple Silicon GPU • 100% offline"
        }
        if viewModel.isModelCached {
            return "Cached on disk • Offline ready"
        }
        return "First run downloads ~1 GB weights once"
    }

    private func latestTranscriptCard(_ session: RecordingSession) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Latest Transcript")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(max(1, session.uniqueSpeakers.count)) speaker\(session.uniqueSpeakers.count <= 1 ? "" : "s")")
                    .font(.system(size: 10, weight: .medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
            }

            Text(session.formattedTranscript(includeTimestamps: false))
                .font(.system(size: 11.5))
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                Button("Copy Plain") {
                    AutoPasteService.copyToClipboard(session.plainText)
                }
                .controlSize(.mini)
                .buttonStyle(.bordered)

                Button("Copy Diarized") {
                    AutoPasteService.copyToClipboard(session.formattedTranscript(includeTimestamps: true))
                }
                .controlSize(.mini)
                .buttonStyle(.bordered)

                if viewModel.summarizingSessionIDs.contains(session.id) {
                    ProgressView()
                        .controlSize(.mini)
                } else if let notes = session.geminiNotes {
                    Button("Copy Notes") {
                        AutoPasteService.copyToClipboard(notes)
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                } else {
                    Button("AI Notes") {
                        viewModel.generateGeminiNotes(for: session.id)
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                }

                Spacer()

                Button("Open in Studio") {
                    viewModel.selectedSessionID = session.id
                    openStudioWindow()
                }
                .controlSize(.mini)
                .buttonStyle(.link)
            }
        }
    }

    private var footerActions: some View {
        HStack {
            Button {
                viewModel.selectedSessionID = nil
                openStudioWindow()
            } label: {
                Label("Transcript Studio", systemImage: "tablecells")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                viewModel.importAndTranscribeFile()
            } label: {
                Label("Import Audio…", systemImage: "waveform.badge.plus")
                    .font(.system(size: 11.5))
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isBusy || viewModel.isRecording)

            Spacer()

            Button(role: .destructive) {
                NSApplication.shared.terminate(nil)
            } label: {
                Text("Quit")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
    }

    private func warningCard(text: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text)
                .font(.system(size: 10.5))
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Privacy Settings", action: action)
                .controlSize(.mini)
                .buttonStyle(.bordered)
        }
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.14)))
    }

    private func openStudioWindow() {
        openWindow(id: "studio")
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct LevelMeterRow: View {
    let label: String
    let level: Float
    let tint: Color

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .leading)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(tint)
                        .frame(width: max(4, geo.size.width * CGFloat(min(1, max(0, level)))))
                        .animation(.easeOut(duration: 0.07), value: level)
                }
            }
            .frame(height: 6)
        }
    }
}
