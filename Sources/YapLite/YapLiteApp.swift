import AppKit
import SwiftUI

@main
struct YapLiteApp: App {
    @StateObject private var viewModel = AppViewModel()

    init() {
        // Enforce telemetry opt-out across any underlying libraries or child processes
        setenv("DO_NOT_TRACK", "1", 1)
        setenv("HF_HUB_DISABLE_TELEMETRY", "1", 1)
        setenv("OTEL_SDK_DISABLED", "true", 1)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarPopoverView(viewModel: viewModel)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: viewModel.menuBarSymbol)
                if viewModel.isRecording {
                    Text(TranscriptSegmentRecord.formatTimestamp(viewModel.recordingElapsed))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                }
            }
        }
        .menuBarExtraStyle(.window)

        Window("YapLite Transcript Studio", id: "studio") {
            TranscriptStudioView(viewModel: viewModel)
        }
        .defaultSize(width: 900, height: 600)
    }
}
