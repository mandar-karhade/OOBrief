import AppKit
import SwiftUI

@MainActor
final class FloatingPillWindowController {
    private var panel: NSPanel?

    func update(viewModel: AppViewModel) {
        guard viewModel.showFloatingHUD, viewModel.shouldDisplayHUDNow else {
            hide()
            return
        }

        if panel == nil {
            let hosting = NSHostingView(rootView: FloatingRecordingPillView(viewModel: viewModel))
            let newPanel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 48),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            newPanel.isFloatingPanel = true
            newPanel.level = .statusBar
            newPanel.backgroundColor = .clear
            newPanel.isOpaque = false
            newPanel.hasShadow = true
            newPanel.hidesOnDeactivate = false
            newPanel.ignoresMouseEvents = false
            newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            newPanel.contentView = hosting
            panel = newPanel
        }

        positionNearBottomCenter()
        panel?.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func positionNearBottomCenter() {
        guard let panel, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let width: CGFloat = 320
        let height: CGFloat = 48
        let x = visible.midX - (width / 2)
        let y = visible.minY + 36
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }
}

struct FloatingRecordingPillView: View {
    @ObservedObject var viewModel: AppViewModel

    var body: some View {
        HStack(spacing: 12) {
            statusIndicator

            VStack(alignment: .leading, spacing: 2) {
                Text(primaryLabel)
                    .font(viewModel.isRecording ? YapTheme.Font.mono : YapTheme.Font.cardTitle)
                    .monospacedDigit()
                    .foregroundStyle(YapTheme.inkPrimary)
                    .lineLimit(1)

                Text(secondaryLabel)
                    .font(YapTheme.Font.caption)
                    .foregroundStyle(YapTheme.inkMuted)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if viewModel.isRecording {
                AudioMiniBars(
                    micLevel: viewModel.micLevel,
                    sysLevel: viewModel.systemLevel,
                    mode: viewModel.captureMode
                )

                Button {
                    viewModel.toggleRecordingFromUI()
                } label: {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Color.white)
                        .frame(width: 8, height: 8)
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(YapTheme.ember)
                        )
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help("Stop & transcribe (\(viewModel.hotkeyPreset.displayString))")
            } else if viewModel.isSpeaking || viewModel.isPreparingTTS {
                Button {
                    viewModel.stopSpeaking()
                } label: {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Color.white)
                        .frame(width: 8, height: 8)
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(YapTheme.ember)
                        )
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help("Stop speaking (\(viewModel.speakHotkeyPreset.displayString))")
            }
        }
        .padding(.horizontal, 12)
        .frame(width: 320, height: 48)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(YapTheme.deepSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(YapTheme.controlBorder, lineWidth: 1)
                )
        )
    }

    @ViewBuilder
    private var statusIndicator: some View {
        if viewModel.isRecording {
            Circle()
                .fill(YapTheme.ember)
                .frame(width: 8, height: 8)
        } else if viewModel.isBusy || viewModel.isPreparingTTS {
            ProgressView()
                .controlSize(.small)
                .frame(width: 14, height: 14)
        } else if viewModel.isSpeaking {
            Image(systemName: "speaker.wave.2.fill")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(YapTheme.ember)
        } else {
            Circle()
                .fill(YapTheme.positive)
                .frame(width: 8, height: 8)
        }
    }

    private var primaryLabel: String {
        if viewModel.isRecording {
            return TranscriptSegmentRecord.formatCompactTimestamp(viewModel.recordingElapsed)
        }
        if viewModel.isPreparingTTS {
            if let prog = viewModel.ttsDownloadProgress {
                return "Kokoro Voice \(Int(prog * 100))%"
            }
            return "Preparing voice…"
        }
        if viewModel.isSpeaking {
            return viewModel.speakingPreviewText.isEmpty ? "Speaking" : viewModel.speakingPreviewText
        }
        if viewModel.isBusy {
            return viewModel.statusHeadline
        }
        return viewModel.toastMessage ?? "Done"
    }

    private var secondaryLabel: String {
        if viewModel.isRecording {
            if viewModel.backgroundChunksDone > 0 {
                return "\(viewModel.captureMode.title) · \(viewModel.backgroundChunksDone)w done"
            }
            return "\(viewModel.captureMode.title) · \(viewModel.hotkeyPreset.displayString)"
        }
        if viewModel.isPreparingTTS {
            return "One-time Neural Engine setup"
        }
        if viewModel.isSpeaking {
            let stopHint = viewModel.speakHotkeyPreset == .disabled ? "Click stop" : "\(viewModel.speakHotkeyPreset.displayString) to stop"
            return "\(viewModel.ttsVoice.shortName) · \(viewModel.ttsSpeed.title) · \(stopHint)"
        }
        return viewModel.statusDetail
    }
}

struct AudioMiniBars: View {
    let micLevel: Float
    let sysLevel: Float
    let mode: CaptureSourceMode

    var body: some View {
        HStack(spacing: 3) {
            if mode.usesMicrophone {
                MeterBar(level: micLevel)
            }
            if mode.usesSystemAudio {
                MeterBar(level: sysLevel)
            }
        }
    }
}

private struct MeterBar: View {
    let level: Float

    var body: some View {
        let clamped = CGFloat(max(0.18, min(1.0, level)))
        RoundedRectangle(cornerRadius: 1.5)
            .fill(clamped > 0.75 ? YapTheme.ember : YapTheme.inkPrimary.opacity(0.8))
            .frame(width: 3, height: 6 + 16 * clamped)
            .animation(.easeOut(duration: 0.08), value: clamped)
    }
}
