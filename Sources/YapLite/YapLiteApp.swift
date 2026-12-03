import AppKit
import SwiftUI

extension Notification.Name {
    static let ooBriefOpenURL = Notification.Name("org.onlyoffline.oobrief.openURL")
    static let ooBriefShowStudio = Notification.Name("org.onlyoffline.oobrief.showStudio")
    static let ooBriefSpeakText = Notification.Name("org.onlyoffline.oobrief.speakText")
}

final class YapAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
    }

    @objc func speakSelectedTextService(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        if let str = pboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !str.isEmpty {
            NotificationCenter.default.post(name: .ooBriefSpeakText, object: str)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            NotificationCenter.default.post(name: .ooBriefOpenURL, object: url)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            NotificationCenter.default.post(name: .ooBriefShowStudio, object: nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // End any open modal sheets (such as Preferences) so AppKit never cancels Quit
        for window in sender.windows {
            for sheet in window.sheets {
                window.endSheet(sheet)
                sheet.orderOut(nil)
            }
            window.makeFirstResponder(nil)
        }
        return .terminateNow
    }
}

@main
struct OOBriefApp: App {
    @NSApplicationDelegateAdaptor(YapAppDelegate.self) private var appDelegate
    @StateObject private var viewModel = AppViewModel()
    @Environment(\.openWindow) private var openWindow

    init() {
        // Enforce telemetry opt-out across any underlying libraries or child processes
        setenv("DO_NOT_TRACK", "1", 1)
        setenv("HF_HUB_DISABLE_TELEMETRY", "1", 1)
        setenv("OTEL_SDK_DISABLED", "true", 1)

        if CommandLine.arguments.contains("--tts-selftest") {
            var finished = false
            Task {
                do {
                    let report = try await KokoroSpeechService().runSelfTest()
                    print(report)
                    fflush(stdout)
                    exit(0)
                } catch {
                    fputs("Self-test failed: \(error.localizedDescription)\n", stderr)
                    fflush(stderr)
                    exit(1)
                }
                finished = true
            }
            while !finished {
                RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
            }
        }
    }

    var body: some Scene {
        Window("OO Brief", id: "studio") {
            TranscriptStudioView(viewModel: viewModel)
                .onOpenURL { url in
                    viewModel.handleIncomingURL(url)
                }
                .onReceive(NotificationCenter.default.publisher(for: .ooBriefShowStudio)) { _ in
                    openWindow(id: "studio")
                    NSApp.activate(ignoringOtherApps: true)
                }
        }
        .defaultSize(width: 1060, height: 640)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Preferences…") {
                    openWindow(id: "studio")
                    NSApp.activate(ignoringOtherApps: true)
                    viewModel.isShowingPreferences = true
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    openWindow(id: "studio")
                    NSApp.activate(ignoringOtherApps: true)
                    viewModel.preferencesSelectedTab = 2
                    viewModel.isShowingPreferences = true
                    viewModel.checkForAppUpdates(manual: true)
                }
            }
            CommandGroup(after: .newItem) {
                Button("Import Audio…") {
                    viewModel.importAndTranscribeFile()
                }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(viewModel.isBusy || viewModel.isRecording)
            }
            CommandGroup(replacing: .appTermination) {
                Button("Quit OO Brief") {
                    viewModel.quitApplication()
                }
                .keyboardShortcut("q", modifiers: .command)
            }
        }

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
    }
}
