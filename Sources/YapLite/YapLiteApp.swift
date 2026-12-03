import AppKit
import SwiftUI

extension Notification.Name {
    static let ooBriefOpenURL = Notification.Name("org.onlyoffline.oobrief.openURL")
}

final class YapAppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            NotificationCenter.default.post(name: .ooBriefOpenURL, object: url)
        }
    }
}

@main
struct OOBriefApp: App {
    @NSApplicationDelegateAdaptor(YapAppDelegate.self) private var appDelegate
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

        Window("OO Brief", id: "studio") {
            TranscriptStudioView(viewModel: viewModel)
                .onOpenURL { url in
                    viewModel.handleIncomingURL(url)
                }
        }
        .defaultSize(width: 1060, height: 640)
    }
}
