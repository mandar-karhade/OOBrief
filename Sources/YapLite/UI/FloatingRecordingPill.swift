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
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 52),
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
        let width: CGFloat = 330
        let height: CGFloat = 54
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
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(secondaryLabel)
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundStyle(.secondary)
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
                    Image(systemName: "stop.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.red))
                }
                .buttonStyle(.plain)
                .help("Stop & Transcribe (\(viewModel.hotkeyPreset.displayString))")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(width: 330, height: 50)
        .background(
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                )
        )
    }

    @ViewBuilder
    private var statusIndicator: some View {
        if viewModel.isRecording {
            Circle()
                .fill(Color.red)
                .frame(width: 10, height: 10)
        } else if viewModel.isBusy {
            ProgressView()
                .controlSize(.small)
                .frame(width: 16, height: 16)
        } else {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.system(size: 14))
        }
    }

    private var primaryLabel: String {
        if viewModel.isRecording {
            return "Recording \(TranscriptSegmentRecord.formatTimestamp(viewModel.recordingElapsed))"
        }
        if viewModel.isBusy {
            return viewModel.statusHeadline
        }
        return viewModel.toastMessage ?? "Done"
    }

    private var secondaryLabel: String {
        if viewModel.isRecording {
            if viewModel.backgroundChunksDone > 0 {
                return "\(viewModel.captureMode.title) • \(viewModel.backgroundChunksDone) chunk\(viewModel.backgroundChunksDone == 1 ? "" : "s") done"
            }
            return "\(viewModel.captureMode.title) • \(viewModel.hotkeyPreset.displayString) to finish"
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
                MeterCapsule(level: micLevel, tint: .orange)
            }
            if mode.usesSystemAudio {
                MeterCapsule(level: sysLevel, tint: .cyan)
            }
        }
    }
}

private struct MeterCapsule: View {
    let level: Float
    let tint: Color

    var body: some View {
        let clamped = CGFloat(max(0.15, min(1.0, level)))
        RoundedRectangle(cornerRadius: 2)
            .fill(tint)
            .frame(width: 4, height: 6 + 18 * clamped)
            .animation(.easeOut(duration: 0.08), value: clamped)
    }
}
