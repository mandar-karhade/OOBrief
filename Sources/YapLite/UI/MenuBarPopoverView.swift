import AppKit
import SwiftUI

struct MenuBarPopoverView: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection

            recordHeroControl

            if viewModel.isRecording {
                liveMetersCard
            }

            if let progress = viewModel.modelProgress, viewModel.isBusy {
                progressCard(progress)
            }

            if let banner = viewModel.permissionBanner {
                warningCard(text: banner) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }

            if let err = viewModel.errorMessage {
                errorCard(err)
            }

            sourceSelectorGroup

            modelStatusRow

            if let latest = viewModel.sessions.first {
                Rectangle()
                    .fill(YapTheme.hairline)
                    .frame(height: 1)

                latestTranscriptSection(latest)
            }

            Rectangle()
                .fill(YapTheme.hairline)
                .frame(height: 1)

            footerBar
        }
        .padding(16)
        .frame(width: 336)
        .background(YapTheme.deepSurface)
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("YapLite")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(YapTheme.inkPrimary)

                Text("Local audio tap & diarizer")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(YapTheme.inkMuted)
            }

            Spacer()

            KeycapBadge(label: viewModel.hotkeyPreset.displayString)
                .help("Tap to latch recording, or hold to push-to-talk")
        }
    }

    // MARK: - Primary Record Control (Moment 1: Off-white idle, Ember live)

    private var recordHeroControl: some View {
        HStack(spacing: 8) {
            Button {
                viewModel.toggleRecordingFromUI()
            } label: {
                HStack(spacing: 10) {
                    if viewModel.isRecording {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.white)
                            .frame(width: 10, height: 10)
                    } else if viewModel.isBusy {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Circle()
                            .fill(YapTheme.ember)
                            .frame(width: 8, height: 8)
                    }

                    Text(recordTitle)
                        .font(.system(size: 13.5, weight: .medium))

                    Spacer()

                    Text(recordRightMeta)
                        .font(.system(size: 11.5, weight: .regular, design: viewModel.isRecording ? .monospaced : .default))
                        .monospacedDigit()
                        .opacity(viewModel.isRecording ? 0.92 : 0.65)
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .frame(maxWidth: .infinity)
                .foregroundStyle(viewModel.isRecording ? Color.white : YapTheme.primaryButtonInk)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(viewModel.isRecording ? YapTheme.ember : YapTheme.primaryButtonFill)
                )
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .disabled(viewModel.isBusy)

            if viewModel.isRecording {
                Button {
                    viewModel.cancelRecording()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(YapTheme.inkSecondary)
                        .frame(width: 44, height: 44)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(YapTheme.card)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(YapTheme.controlBorder, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help("Discard recording")
            }
        }
    }

    private var recordTitle: String {
        if viewModel.isRecording {
            return "Stop & transcribe"
        }
        if viewModel.isBusy {
            return "Processing"
        }
        return "Start recording"
    }

    private var recordRightMeta: String {
        if viewModel.isRecording {
            if viewModel.backgroundChunksDone > 0 {
                return "\(TranscriptSegmentRecord.formatCompactTimestamp(viewModel.recordingElapsed)) · \(viewModel.backgroundChunksDone)w"
            }
            return TranscriptSegmentRecord.formatCompactTimestamp(viewModel.recordingElapsed)
        }
        return "Tap or hold"
    }

    // MARK: - Segmented Studio Level Meters

    private var liveMetersCard: some View {
        VStack(spacing: 6) {
            if viewModel.captureMode.usesMicrophone {
                SegmentedStudioMeter(label: "Mic", level: viewModel.micLevel)
            }
            if viewModel.captureMode.usesSystemAudio {
                SegmentedStudioMeter(label: "System", level: viewModel.systemLevel)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(YapTheme.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(YapTheme.hairline, lineWidth: 1)
        )
    }

    // MARK: - Source Selector (Nested Radius: outer 12, pad 4 -> inner 8)

    private var sourceSelectorGroup: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Audio source")
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(YapTheme.inkMuted)

            VStack(spacing: 2) {
                ForEach(CaptureSourceMode.allCases) { mode in
                    let selected = (viewModel.captureMode == mode)
                    Button {
                        if !viewModel.isRecording {
                            withAnimation(.easeOut(duration: 0.14)) {
                                viewModel.captureMode = mode
                            }
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: cleanSymbol(for: mode))
                                .font(.system(size: 13, weight: .regular))
                                .foregroundStyle(selected ? YapTheme.inkPrimary : YapTheme.inkMuted)
                                .frame(width: 18, alignment: .center)

                            Text(mode.title)
                                .font(.system(size: 13, weight: selected ? .medium : .regular))
                                .foregroundStyle(selected ? YapTheme.inkPrimary : YapTheme.inkSecondary)

                            Spacer()

                            if selected {
                                Circle()
                                    .fill(YapTheme.ember)
                                    .frame(width: 6, height: 6)
                            }
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(selected ? YapTheme.raised : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .disabled(viewModel.isRecording)
                }
            }
            .padding(4)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(YapTheme.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(YapTheme.hairline, lineWidth: 1)
            )
        }
    }

    private func cleanSymbol(for mode: CaptureSourceMode) -> String {
        switch mode {
        case .systemAndMic:
            return "waveform"
        case .micOnly:
            return "mic"
        case .systemOnly:
            return "speaker.wave.2"
        }
    }

    // MARK: - Model Status Bar

    private var modelStatusRow: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(viewModel.isModelWarmInRAM ? YapTheme.positive : (viewModel.isModelCached ? YapTheme.inkMuted : YapTheme.ember))
                .frame(width: 6, height: 6)

            Text("MOSS 0.9B · \(viewModel.mossPrecision.rawValue.uppercased())")
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(YapTheme.inkSecondary)

            Text("·")
                .foregroundStyle(YapTheme.inkMuted)

            Text(modelStateShort)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(YapTheme.inkMuted)
                .lineLimit(1)

            Spacer()

            if !viewModel.isModelWarmInRAM && !viewModel.isBusy && !viewModel.isRecording {
                Button {
                    viewModel.preloadModelNow()
                } label: {
                    Text(viewModel.isModelCached ? "Load" : "Download")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(YapTheme.inkPrimary)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(YapTheme.raised)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(YapTheme.controlBorder, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(YapTheme.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(YapTheme.hairline, lineWidth: 1)
        )
    }

    private var modelStateShort: String {
        if viewModel.isModelWarmInRAM {
            return "GPU active"
        }
        if viewModel.isModelCached {
            return "Offline ready"
        }
        return "1 GB download"
    }

    // MARK: - Latest Transcript Preview

    private func latestTranscriptSection(_ session: RecordingSession) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Latest")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(YapTheme.inkMuted)

                Spacer()

                Text("\(TranscriptSegmentRecord.formatCompactTimestamp(session.durationSeconds)) · \(max(1, session.uniqueSpeakers.count)) spk")
                    .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(YapTheme.inkMuted)
            }

            Text(session.plainText.isEmpty ? "No speech segments" : session.plainText)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(YapTheme.inkPrimary)
                .lineSpacing(2)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                popoverSecondaryButton("Copy") {
                    AutoPasteService.copyToClipboard(session.plainText)
                }

                if viewModel.summarizingSessionIDs.contains(session.id) {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(height: 24)
                } else if let notes = session.geminiNotes {
                    popoverSecondaryButton("Copy notes") {
                        AutoPasteService.copyToClipboard(notes)
                    }
                } else {
                    popoverSecondaryButton("Summarize") {
                        viewModel.generateGeminiNotes(for: session.id)
                    }
                }

                Spacer()

                Button {
                    viewModel.selectedSessionID = session.id
                    openStudioWindow()
                } label: {
                    HStack(spacing: 4) {
                        Text("Open")
                            .font(.system(size: 12, weight: .medium))
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(YapTheme.inkSecondary)
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
            }
        }
    }

    private func popoverSecondaryButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(YapTheme.inkPrimary)
                .padding(.horizontal, 10)
                .frame(height: 24)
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

    // MARK: - Footer & Alerts

    private var footerBar: some View {
        HStack(spacing: 16) {
            Button {
                viewModel.selectedSessionID = nil
                openStudioWindow()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "tablecells")
                        .font(.system(size: 12, weight: .regular))
                    Text("Studio")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .foregroundStyle(YapTheme.inkPrimary)
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()

            Button {
                viewModel.importAndTranscribeFile()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "waveform.badge.plus")
                        .font(.system(size: 12, weight: .regular))
                    Text("Import")
                        .font(.system(size: 12.5, weight: .regular))
                }
                .foregroundStyle(YapTheme.inkSecondary)
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .disabled(viewModel.isBusy || viewModel.isRecording)

            Spacer()

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Text("Quit")
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(YapTheme.inkMuted)
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
        }
    }

    private func progressCard(_ progress: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: min(max(progress, 0), 1))
                .controlSize(.small)
                .tint(YapTheme.ember)
            Text(viewModel.statusHeadline)
                .font(.system(size: 11.5))
                .foregroundStyle(YapTheme.inkSecondary)
                .lineLimit(1)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(YapTheme.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(YapTheme.hairline, lineWidth: 1)
        )
    }

    private func warningCard(text: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(YapTheme.inkPrimary)
                .fixedSize(horizontal: false, vertical: true)
            popoverSecondaryButton("Privacy settings", action: action)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(YapTheme.ember.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(YapTheme.ember.opacity(0.25), lineWidth: 1)
        )
    }

    private func errorCard(_ err: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 13))
                .foregroundStyle(YapTheme.danger)
            Text(err)
                .font(.system(size: 11.5))
                .foregroundStyle(YapTheme.inkPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button {
                viewModel.errorMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(YapTheme.inkMuted)
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(YapTheme.danger.opacity(0.10))
        )
    }

    private func openStudioWindow() {
        openWindow(id: "studio")
        NSApp.activate(ignoringOtherApps: true)
    }
}
