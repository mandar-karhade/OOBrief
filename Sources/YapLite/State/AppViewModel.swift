import AppKit
import AVFoundation
import Foundation
import MossTranscribe
import UniformTypeIdentifiers

@MainActor
final class AppViewModel: ObservableObject {
    // MARK: - Persisted Preferences

    @Published var captureMode: CaptureSourceMode {
        didSet {
            if captureMode.usesSystemAudio && !activePlanTier.allowsSystemAudio {
                captureMode = .micOnly
                return
            }
            UserDefaults.standard.set(captureMode.rawValue, forKey: "yaplite.captureMode")
        }
    }

    @Published var audioStoragePolicy: AudioStoragePolicy {
        didSet { UserDefaults.standard.set(audioStoragePolicy.rawValue, forKey: "yaplite.audioStoragePolicy") }
    }

    @Published var pasteBehavior: PasteBehavior {
        didSet { UserDefaults.standard.set(pasteBehavior.rawValue, forKey: "yaplite.pasteBehavior") }
    }

    @Published var hotkeyPreset: HotkeyPreset {
        didSet {
            UserDefaults.standard.set(hotkeyPreset.rawValue, forKey: "yaplite.hotkeyPreset")
            bindGlobalHotkey()
        }
    }

    @Published var speakHotkeyPreset: SpeakHotkeyPreset {
        didSet {
            UserDefaults.standard.set(speakHotkeyPreset.rawValue, forKey: "oobrief.speakHotkeyPreset")
            bindSpeakHotkey()
        }
    }

    @Published var ttsVoice: TTSVoicePreset {
        didSet {
            UserDefaults.standard.set(ttsVoice.rawValue, forKey: "oobrief.kokoroGradeAVoice")
        }
    }

    @Published var ttsSpeed: TTSSpeedChoice {
        didSet {
            UserDefaults.standard.set(ttsSpeed.rawValue, forKey: "oobrief.ttsSpeed")
            kokoroService.updatePlaybackRate(ttsSpeed)
        }
    }

    @Published var mossPrecision: MossPrecisionChoice {
        didSet {
            UserDefaults.standard.set(mossPrecision.rawValue, forKey: "yaplite.mossPrecision")
            refreshModelCacheState()
            warmUpModelSilently()
        }
    }

    @Published var enableEchoCancellation: Bool {
        didSet { UserDefaults.standard.set(enableEchoCancellation, forKey: "yaplite.enableAEC") }
    }

    @Published var showFloatingHUD: Bool {
        didSet {
            UserDefaults.standard.set(showFloatingHUD, forKey: "yaplite.showFloatingHUD")
            pillController.update(viewModel: self)
        }
    }

    @Published var notesCLIProvider: NotesCLIProvider {
        didSet { UserDefaults.standard.set(notesCLIProvider.rawValue, forKey: "yaplite.notesCLIProvider") }
    }

    @Published var autoGenerateGeminiNotes: Bool {
        didSet {
            if autoGenerateGeminiNotes && !activePlanTier.allowsAICLI {
                autoGenerateGeminiNotes = false
                return
            }
            UserDefaults.standard.set(autoGenerateGeminiNotes, forKey: "yaplite.autoGeminiNotes")
        }
    }

    @Published var geminiModelOverride: String {
        didSet { UserDefaults.standard.set(geminiModelOverride, forKey: "yaplite.geminiModel") }
    }

    @Published var promptTemplates: [PromptTemplate] {
        didSet { savePromptTemplates() }
    }

    @Published var defaultPromptID: String {
        didSet {
            if !activePlanTier.allowsCustomPrompts && defaultPromptID != oldValue {
                defaultPromptID = oldValue
                return
            }
            UserDefaults.standard.set(defaultPromptID, forKey: "yaplite.defaultPromptID")
        }
    }

    /// Defaults to OFF so OO Brief makes zero background network connections unless opted in.
    @Published var autoCheckUpdates: Bool {
        didSet { UserDefaults.standard.set(autoCheckUpdates, forKey: "oobrief.autoCheckUpdates") }
    }

    // MARK: - Live Runtime State

    @Published private(set) var isRecording = false
    @Published private(set) var isBusy = false
    @Published private(set) var summarizingSessionIDs: Set<UUID> = []
    @Published private(set) var isSynthesizingPrompt = false
    @Published var isShowingPreferences: Bool = false
    @Published var preferencesSelectedTab: Int = 0
    @Published var selectedPreferencesPromptID: String = PromptTemplate.meetingNotesID
    @Published var expandExampleBuilderInPreferences: Bool = false
    @Published private(set) var recordingElapsed: Double = 0
    @Published private(set) var micLevel: Float = 0
    @Published private(set) var systemLevel: Float = 0
    @Published private(set) var backgroundChunksDone: Int = 0

    @Published private(set) var statusHeadline: String = "Ready"
    @Published private(set) var statusDetail: String = "Local unified ASR + diarization"
    @Published private(set) var modelProgress: Double? = nil
    @Published private(set) var isModelCached: Bool = false
    @Published private(set) var isModelWarmInRAM: Bool = false
    @Published private(set) var isWarmingModelInBackground: Bool = false

    @Published var errorMessage: String? = nil
    @Published var permissionBanner: String? = nil
    @Published var accessibilityBanner: String? = nil
    @Published private(set) var isSpeaking: Bool = false
    @Published private(set) var isPreparingTTS: Bool = false
    @Published private(set) var isTTSWarmInRAM: Bool = false
    @Published private(set) var ttsDownloadProgress: Double? = nil
    @Published private(set) var speakingPreviewText: String = ""
    @Published private(set) var toastMessage: String? = nil
    @Published private(set) var verifiedLicense: VerifiedLicenseInfo? = nil
    @Published private(set) var meetingsUsedThisWeek: Int = 0
    @Published private(set) var meetingsUsedThisMonth: Int = 0
    @Published private(set) var isRequestingFreePass: Bool = false
    @Published private(set) var isActivatingLicense: Bool = false
    @Published private(set) var availableUpdate: AvailableAppUpdate? = nil
    @Published private(set) var isCheckingForUpdates: Bool = false
    @Published var updateCheckFeedback: String? = nil

    // MARK: - Sessions & Playback

    @Published var sessions: [RecordingSession] = []
    @Published var selectedSessionID: UUID? = nil
    @Published private(set) var playingSessionID: UUID? = nil

    private let captureEngine = UnifiedAudioCaptureEngine()
    private let mossService = MossEngineService()
    private let kokoroService = KokoroSpeechService()
    private let hotkeyManager = GlobalHotkeyManager()
    private let pillController = FloatingPillWindowController()

    private var activeRollingCoordinator: RollingTranscriptionCoordinator?
    private var meterTimer: Timer?
    private var hotkeyDownTimestamp: CFAbsoluteTime? = nil
    private var audioPlayer: AVAudioPlayer?

    var shouldDisplayHUDNow: Bool {
        isRecording || isBusy || isSpeaking || isPreparingTTS || toastMessage != nil
    }

    var menuBarSymbol: String {
        if isRecording {
            return "record.circle.fill"
        }
        if isSpeaking {
            return "speaker.wave.2.fill"
        }
        if isBusy || isPreparingTTS {
            return "ellipsis.circle"
        }
        return "waveform.badge.mic"
    }

    var appSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("OOBrief", isDirectory: true)
    }

    private var legacyYapLiteSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("YapLite", isDirectory: true)
    }

    private var legacyAppSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("MyYap", isDirectory: true)
    }

    var recordingsDirectory: URL {
        appSupportDirectory.appendingPathComponent("Recordings", isDirectory: true)
    }

    private var historyFileURL: URL {
        appSupportDirectory.appendingPathComponent("history.json")
    }

    init() {
        let defaults = UserDefaults.standard
        let storedLicense = LicenseManager.loadStoredLicense()
        let initialTier = storedLicense?.tier ?? .starter
        if let savedMode = CaptureSourceMode(rawValue: defaults.string(forKey: "yaplite.captureMode") ?? "") {
            self.captureMode = (!initialTier.allowsSystemAudio && savedMode.usesSystemAudio) ? .micOnly : savedMode
        } else {
            self.captureMode = initialTier.allowsSystemAudio ? .systemAndMic : .micOnly
        }
        self.audioStoragePolicy = AudioStoragePolicy(rawValue: defaults.string(forKey: "yaplite.audioStoragePolicy") ?? "") ?? .compressedM4A
        self.pasteBehavior = PasteBehavior(rawValue: defaults.string(forKey: "yaplite.pasteBehavior") ?? "") ?? .saveOnly
        self.hotkeyPreset = HotkeyPreset(rawValue: defaults.string(forKey: "yaplite.hotkeyPreset") ?? "") ?? .optionSpace
        self.speakHotkeyPreset = SpeakHotkeyPreset(rawValue: defaults.string(forKey: "oobrief.speakHotkeyPreset") ?? "") ?? .optionS
        self.ttsVoice = TTSVoicePreset(rawValue: defaults.string(forKey: "oobrief.kokoroGradeAVoice") ?? "") ?? .afHeart
        self.ttsSpeed = TTSSpeedChoice(rawValue: defaults.string(forKey: "oobrief.ttsSpeed") ?? "") ?? .x1_0
        self.mossPrecision = MossPrecisionChoice(rawValue: defaults.string(forKey: "yaplite.mossPrecision") ?? "") ?? .int5
        self.enableEchoCancellation = defaults.bool(forKey: "yaplite.enableAEC")
        if defaults.object(forKey: "yaplite.showFloatingHUD") == nil {
            self.showFloatingHUD = true
        } else {
            self.showFloatingHUD = defaults.bool(forKey: "yaplite.showFloatingHUD")
        }
        if let savedCLI = defaults.string(forKey: "yaplite.notesCLIProvider"),
           let parsedCLI = NotesCLIProvider(rawValue: savedCLI) {
            self.notesCLIProvider = parsedCLI
        } else {
            self.notesCLIProvider = NotesCLIProvider.allCases.first {
                GeminiCLIService.resolveBinary(for: $0) != nil
            } ?? .antigravity
        }
        self.autoGenerateGeminiNotes = initialTier.allowsAICLI && defaults.bool(forKey: "yaplite.autoGeminiNotes")
        self.geminiModelOverride = defaults.string(forKey: "yaplite.geminiModel") ?? ""

        var loadedTemplates: [PromptTemplate]
        if let data = defaults.data(forKey: "yaplite.promptTemplates"),
           let decoded = try? JSONDecoder().decode([PromptTemplate].self, from: data),
           !decoded.isEmpty {
            loadedTemplates = decoded
            // Ensure any newly introduced built-ins exist
            for builtin in PromptTemplate.builtInTemplates where !loadedTemplates.contains(where: { $0.id == builtin.id }) {
                loadedTemplates.append(builtin)
            }
        } else {
            loadedTemplates = PromptTemplate.builtInTemplates
            if let legacyPrompt = defaults.string(forKey: "yaplite.geminiPrompt"),
               !legacyPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               legacyPrompt != GeminiCLIService.defaultPrompt,
               let idx = loadedTemplates.firstIndex(where: { $0.id == PromptTemplate.meetingNotesID }) {
                loadedTemplates[idx].prompt = legacyPrompt
            }
        }
        self.promptTemplates = loadedTemplates

        let savedDefaultID = defaults.string(forKey: "yaplite.defaultPromptID") ?? PromptTemplate.meetingNotesID
        if loadedTemplates.contains(where: { $0.id == savedDefaultID }) {
            self.defaultPromptID = savedDefaultID
            self.selectedPreferencesPromptID = savedDefaultID
        } else {
            let fallbackID = loadedTemplates.first?.id ?? PromptTemplate.meetingNotesID
            self.defaultPromptID = fallbackID
            self.selectedPreferencesPromptID = fallbackID
        }

        self.autoCheckUpdates = defaults.bool(forKey: "oobrief.autoCheckUpdates")
        self.verifiedLicense = LicenseManager.loadStoredLicense()
        self.meetingsUsedThisWeek = LicenseManager.meetingsUsedThisWeek()
        self.meetingsUsedThisMonth = LicenseManager.meetingsUsedThisMonth()

        migrateLegacyAppSupportIfNeeded()
        loadHistory()
        refreshModelCacheState()
        bindGlobalHotkey()
        bindSpeakHotkey()
        bindIncomingURLObserver()
        bindIncomingSpeakServiceObserver()
        warmUpModelSilently()
        kokoroService.preloadSilently { [weak self] in
            self?.isTTSWarmInRAM = true
        }
        if self.autoCheckUpdates {
            checkForAppUpdates(manual: false)
        }
    }

    // MARK: - 3-Tier Plan, Quotas, Magic Links & Updates

    var activePlanTier: PlanTier {
        verifiedLicense?.tier ?? .starter
    }

    var isProLicensed: Bool {
        activePlanTier == .lifetimePro
    }

    var canRunAIFeatures: Bool {
        activePlanTier.allowsAICLI
    }

    func refreshQuotaCounters() {
        meetingsUsedThisWeek = LicenseManager.meetingsUsedThisWeek()
        meetingsUsedThisMonth = LicenseManager.meetingsUsedThisMonth()
    }

    func checkForAppUpdates(manual: Bool = true) {
        guard !isCheckingForUpdates else { return }
        if manual {
            updateCheckFeedback = nil
            isCheckingForUpdates = true
        }
        Task {
            do {
                let update = try await UpdateChecker.checkForUpdates(manual: manual)
                self.isCheckingForUpdates = false
                if let update {
                    self.availableUpdate = update
                    if manual {
                        self.updateCheckFeedback = "OO Brief \(update.version) is available!"
                    }
                } else if manual {
                    self.updateCheckFeedback = "You're on the latest version (v\(UpdateChecker.currentVersion))."
                }
            } catch {
                self.isCheckingForUpdates = false
                if manual {
                    self.updateCheckFeedback = error.localizedDescription
                }
            }
        }
    }

    func requestFreeEmailPass(email: String, completion: @escaping (Result<String, Error>) -> Void) {
        guard !isRequestingFreePass else { return }
        isRequestingFreePass = true
        Task {
            do {
                let msg = try await LicenseManager.requestFreeEmailPass(email: email)
                self.isRequestingFreePass = false
                completion(.success(msg))
            } catch {
                self.isRequestingFreePass = false
                completion(.failure(error))
            }
        }
    }

    private func bindIncomingURLObserver() {
        NotificationCenter.default.addObserver(
            forName: .ooBriefOpenURL,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let url = note.object as? URL else { return }
            Task { @MainActor in
                self?.handleIncomingURL(url)
            }
        }
    }

    func handleIncomingURL(_ url: URL) {
        let scheme = url.scheme?.lowercased() ?? ""
        guard scheme == "oobrief" || scheme == "yaplite" else { return }
        let host = url.host?.lowercased() ?? ""
        if host == "activate" || url.absoluteString.contains("key=") {
            activateLicenseAsync(input: url.absoluteString) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let info):
                    self.showTransientToast("\(info.tier.displayName) activated (\(info.subject))")
                case .failure(let err):
                    self.errorMessage = err.localizedDescription
                    self.showTransientToast("License activation failed")
                }
            }
        }
    }

    @discardableResult
    func activateLicense(input: String) throws -> VerifiedLicenseInfo {
        let info = try LicenseManager.activate(input: input)
        self.verifiedLicense = info
        if info.tier.allowsSystemAudio && self.captureMode == .micOnly {
            self.captureMode = .systemAndMic
        }
        if !info.tier.allowsAICLI {
            self.autoGenerateGeminiNotes = false
        }
        self.errorMessage = nil
        self.showTransientToast("\(info.tier.displayName) activated")
        return info
    }

    func activateLicenseAsync(
        input: String,
        completion: @escaping (Result<VerifiedLicenseInfo, Error>) -> Void
    ) {
        guard !isActivatingLicense else { return }
        isActivatingLicense = true
        Task {
            do {
                let info = try await LicenseManager.activateAsync(input: input)
                await MainActor.run {
                    self.isActivatingLicense = false
                    self.verifiedLicense = info
                    if info.tier.allowsSystemAudio && self.captureMode == .micOnly {
                        self.captureMode = .systemAndMic
                    }
                    if !info.tier.allowsAICLI {
                        self.autoGenerateGeminiNotes = false
                    }
                    self.errorMessage = nil
                    self.showTransientToast("\(info.tier.displayName) activated")
                    completion(.success(info))
                }
            } catch {
                await MainActor.run {
                    self.isActivatingLicense = false
                    completion(.failure(error))
                }
            }
        }
    }

    func deactivateLicense() {
        LicenseManager.deactivate()
        self.verifiedLicense = nil
        self.captureMode = .micOnly
        self.autoGenerateGeminiNotes = false
        self.showTransientToast("License removed from this Mac")
    }

    func quitApplication() {
        if isRecording {
            _ = try? captureEngine.stop()
            isRecording = false
        }
        stopSpeaking()
        stopPlayback()
        pillController.hide()
        isShowingPreferences = false

        for window in NSApplication.shared.windows {
            for sheet in window.sheets {
                window.endSheet(sheet)
                sheet.orderOut(nil)
            }
            window.makeFirstResponder(nil)
            window.orderOut(nil)
        }

        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        NSApplication.shared.terminate(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            exit(0)
        }
    }

    func openLicensePreferences(message: String? = nil, toast: String? = nil) {
        NotificationCenter.default.post(name: .ooBriefShowStudio, object: nil)
        preferencesSelectedTab = 2
        isShowingPreferences = true
        if let message {
            errorMessage = message
        }
        if let toast {
            showTransientToast(toast)
        }
    }

    @discardableResult
    func ensureAICLIAllowedOrReport() -> Bool {
        if activePlanTier.allowsAICLI { return true }
        openLicensePreferences(
            message: "Lifetime Pro is required to run AI subscriptions.",
            toast: "Unlock Lifetime Pro"
        )
        return false
    }

    @discardableResult
    func ensureCustomPromptsAllowedOrReport() -> Bool {
        if activePlanTier.allowsCustomPrompts { return true }
        openLicensePreferences(
            message: "Register a Free Account ($0) to unlock custom prompt management.",
            toast: "Register email for custom prompts"
        )
        return false
    }

    @discardableResult
    func ensureSystemAudioAllowedOrReport() -> Bool {
        if activePlanTier.allowsSystemAudio { return true }
        openLicensePreferences(
            message: "Register a Free Account ($0) to unlock system sound capture.",
            toast: "Register email for system sound"
        )
        return false
    }

    // MARK: - Global Hotkey (Tap to Latch OR Hold to Push-to-Talk)

    private func bindGlobalHotkey() {
        hotkeyManager.register(
            preset: hotkeyPreset,
            onKeyDown: { [weak self] in
                Task { @MainActor in
                    self?.handleHotkeyDown()
                }
            },
            onKeyUp: { [weak self] in
                Task { @MainActor in
                    self?.handleHotkeyUp()
                }
            }
        )
    }

    private func bindSpeakHotkey() {
        hotkeyManager.registerSpeak(preset: speakHotkeyPreset) { [weak self] in
            Task { @MainActor in
                self?.handleSpeakHotkeyPressed()
            }
        }
    }

    private func bindIncomingSpeakServiceObserver() {
        NotificationCenter.default.addObserver(
            forName: .ooBriefSpeakText,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let text = note.object as? String else { return }
            Task { @MainActor in
                self?.speakText(text)
            }
        }
    }

    func handleSpeakHotkeyPressed() {
        if isSpeaking || isPreparingTTS {
            stopSpeaking()
            return
        }
        guard !isRecording else { return }

        Task { @MainActor in
            let grabbed = await SelectedTextGrabber.grabSelectedText()
            switch grabbed {
            case .text(let text):
                self.accessibilityBanner = nil
                self.speakText(text)
            case .needsAccessibilityPermission:
                self.accessibilityBanner = "Allow OO Brief in System Settings → Privacy & Security → Accessibility to speak selected text anywhere."
                self.showTransientToast("Allow Accessibility to read selected text")
            case .empty:
                self.showTransientToast("Select text first, then press \(self.speakHotkeyPreset.displayString)")
            }
        }
    }

    func speakClipboard() {
        if isSpeaking || isPreparingTTS {
            stopSpeaking()
            return
        }
        guard let str = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !str.isEmpty else {
            showTransientToast("Clipboard has no text")
            return
        }
        speakText(str)
    }

    func speakText(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if isRecording { return }

        stopPlayback()
        errorMessage = nil
        let warm = kokoroService.isWarmInRAM
        isTTSWarmInRAM = warm
        isPreparingTTS = !warm
        isSpeaking = false
        ttsDownloadProgress = nil
        if !warm {
            speakingPreviewText = "Preparing studio voice…"
            pillController.update(viewModel: self)
        }

        kokoroService.speak(
            rawText: trimmed,
            voice: ttsVoice,
            speed: ttsSpeed,
            onPreparing: { [weak self] progress, label in
                guard let self else { return }
                self.isPreparingTTS = true
                self.ttsDownloadProgress = progress
                self.speakingPreviewText = label
                self.pillController.update(viewModel: self)
            },
            onSpeakingChunk: { [weak self] preview in
                guard let self else { return }
                self.isTTSWarmInRAM = true
                self.isPreparingTTS = false
                self.ttsDownloadProgress = nil
                self.isSpeaking = true
                self.speakingPreviewText = preview
                self.pillController.update(viewModel: self)
            },
            onFinished: { [weak self] in
                guard let self else { return }
                self.isPreparingTTS = false
                self.isSpeaking = false
                self.ttsDownloadProgress = nil
                self.speakingPreviewText = ""
                self.pillController.update(viewModel: self)
            },
            onError: { [weak self] message in
                guard let self else { return }
                self.isPreparingTTS = false
                self.isSpeaking = false
                self.ttsDownloadProgress = nil
                self.speakingPreviewText = ""
                self.errorMessage = "Speech failed: \(message)"
                self.pillController.update(viewModel: self)
            }
        )
    }

    func stopSpeaking() {
        kokoroService.stop()
        isPreparingTTS = false
        isSpeaking = false
        ttsDownloadProgress = nil
        speakingPreviewText = ""
        pillController.update(viewModel: self)
    }

    private func handleHotkeyDown() {
        guard !isBusy else { return }
        if isRecording {
            hotkeyDownTimestamp = nil
            stopAndTranscribe()
        } else {
            hotkeyDownTimestamp = CFAbsoluteTimeGetCurrent()
            startRecording()
        }
    }

    private func handleHotkeyUp() {
        guard isRecording, let pressedAt = hotkeyDownTimestamp else { return }
        hotkeyDownTimestamp = nil
        let heldSeconds = CFAbsoluteTimeGetCurrent() - pressedAt
        if heldSeconds >= 0.45 {
            stopAndTranscribe()
        }
    }

    func toggleRecordingFromUI() {
        guard !isBusy else { return }
        hotkeyDownTimestamp = nil
        if isRecording {
            stopAndTranscribe()
        } else {
            startRecording()
        }
    }

    func cancelRecording() {
        guard isRecording else { return }
        stopMeterTimer()
        captureEngine.stopAndDiscard()
        activeRollingCoordinator = nil
        isRecording = false
        recordingElapsed = 0
        backgroundChunksDone = 0
        micLevel = 0
        systemLevel = 0
        statusHeadline = "Cancelled"
        statusDetail = "Recording discarded"
        pillController.update(viewModel: self)
    }

    // MARK: - Recording & Rolling Multi-Hour Inference

    func startRecording() {
        guard !isRecording, !isBusy else { return }
        refreshQuotaCounters()
        if captureMode.usesSystemAudio && !activePlanTier.allowsSystemAudio {
            _ = ensureSystemAudioAllowedOrReport()
            return
        }

        if case .blockedReason(let reason) = LicenseManager.checkCanStartMeeting(for: activePlanTier) {
            openLicensePreferences(message: reason, toast: "Meeting limit reached")
            return
        }

        errorMessage = nil
        permissionBanner = nil
        stopSpeaking()
        stopPlayback()

        let coordinator = RollingTranscriptionCoordinator(
            mossService: mossService,
            choice: mossPrecision
        )
        activeRollingCoordinator = coordinator
        backgroundChunksDone = 0

        do {
            try captureEngine.start(
                mode: captureMode,
                storagePolicy: audioStoragePolicy,
                saveDirectory: recordingsDirectory,
                enableEchoCancellation: enableEchoCancellation
            ) { [weak self] windowSlice in
                // Triggered automatically every 30 minutes during multi-hour recordings
                Task {
                    await coordinator.enqueue(slice: windowSlice) { _, _ in }
                    let doneCount = await coordinator.completedWindowsCount
                    await MainActor.run {
                        self?.backgroundChunksDone = doneCount
                        self?.isModelWarmInRAM = true
                        self?.refreshModelCacheState()
                    }
                }
            }

            isRecording = true
            recordingElapsed = 0
            statusHeadline = "Recording"
            statusDetail = captureMode.title
            startMeterTimer()
            pillController.update(viewModel: self)
        } catch {
            activeRollingCoordinator = nil
            isRecording = false
            errorMessage = error.localizedDescription
            statusHeadline = "Capture Error"
            statusDetail = error.localizedDescription
            pillController.update(viewModel: self)
        }
    }

    func stopAndTranscribe() {
        guard isRecording else { return }
        stopMeterTimer()
        isRecording = false
        micLevel = 0
        systemLevel = 0

        let coordinator = activeRollingCoordinator
        activeRollingCoordinator = nil

        let summary: StoppedCaptureSummary
        do {
            summary = try captureEngine.stop()
        } catch {
            errorMessage = error.localizedDescription
            statusHeadline = "Capture Stopped"
            statusDetail = error.localizedDescription
            pillController.update(viewModel: self)
            return
        }

        if summary.hadSilentSystemTapWarning {
            permissionBanner = "System audio delivered only silence. Check System Settings → Privacy & Security → Screen & System Audio Recording and enable OO Brief."
        }

        guard let coordinator else { return }

        isBusy = true
        modelProgress = nil
        statusHeadline = isModelWarmInRAM ? "Transcribing & Diarizing…" : "Loading MOSS 0.9B MLX…"
        statusDetail = "\(TranscriptSegmentRecord.formatTimestamp(summary.durationSeconds)) captured"
        pillController.update(viewModel: self)

        let chosenPrecision = mossPrecision
        let activeMode = captureMode
        let activePaste = pasteBehavior

        Task {
            do {
                if let finalSlice = summary.finalSlice {
                    await coordinator.enqueue(slice: finalSlice) { [weak self] fraction, message in
                        Task { @MainActor in
                            guard let self else { return }
                            if let fraction { self.modelProgress = fraction }
                            self.statusHeadline = message
                            self.pillController.update(viewModel: self)
                        }
                    }
                }

                let stitched = try await coordinator.finish(totalDurationSeconds: summary.durationSeconds)
                self.backgroundChunksDone = 0
                self.isModelWarmInRAM = (self.mossService.currentLoadedVariant == chosenPrecision)
                self.refreshModelCacheState()

                // Silence / dead-mic guard: discard silent files & never paste Qwen hallucinations
                guard stitched.hadAudibleSpeech, !stitched.plainText.isEmpty else {
                    if let savedURL = summary.savedAudioURL {
                        try? FileManager.default.removeItem(at: savedURL)
                    }
                    self.isBusy = false
                    self.modelProgress = nil
                    self.statusHeadline = "No Speech Detected"
                    self.statusDetail = "Check microphone power or system audio playback"
                    self.showTransientToast("No audio signal detected (check mic / volume)")
                    return
                }

                self.finishSession(
                    stitched: stitched,
                    mode: activeMode,
                    audioFileName: summary.savedAudioURL?.lastPathComponent,
                    customTitle: nil,
                    pasteMode: activePaste,
                    precision: chosenPrecision
                )
            } catch {
                self.backgroundChunksDone = 0
                self.isBusy = false
                self.modelProgress = nil
                self.errorMessage = error.localizedDescription
                self.statusHeadline = "Inference Failed"
                self.statusDetail = error.localizedDescription
                self.pillController.update(viewModel: self)
            }
        }
    }

    // MARK: - Automatic Silent Model Preload & File Import

    func warmUpModelSilently() {
        guard !isWarmingModelInBackground else { return }
        let chosen = mossPrecision
        if mossService.currentLoadedVariant == chosen {
            isModelWarmInRAM = true
            return
        }

        isWarmingModelInBackground = true
        let needsDownload = !isModelCached
        if needsDownload {
            modelProgress = 0
        }

        Task {
            do {
                _ = try await mossService.ensureLoaded(choice: chosen) { [weak self] fraction, _ in
                    guard needsDownload else { return }
                    Task { @MainActor in
                        self?.modelProgress = fraction
                    }
                }
                self.isWarmingModelInBackground = false
                self.modelProgress = nil
                self.isModelWarmInRAM = true
                self.refreshModelCacheState()
            } catch {
                self.isWarmingModelInBackground = false
                self.modelProgress = nil
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func importAndTranscribeFile() {
        guard !isBusy, !isRecording else { return }
        refreshQuotaCounters()

        if case .blockedReason(let reason) = LicenseManager.checkCanStartMeeting(for: activePlanTier) {
            openLicensePreferences(message: reason, toast: "Meeting limit reached")
            return
        }

        let panel = NSOpenPanel()
        panel.title = "Import Audio File"
        panel.allowedContentTypes = [.audio, .wav, .mpeg4Audio, .mp3, .aiff]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let sourceURL = panel.url else { return }

        errorMessage = nil
        isBusy = true
        modelProgress = 0
        statusHeadline = "Streaming \(sourceURL.lastPathComponent)…"
        statusDetail = "Bounded 30-min MOSS windows + speaker stitching"
        pillController.update(viewModel: self)

        let chosen = mossPrecision
        let storagePref = audioStoragePolicy
        let maxAllowedDuration = activePlanTier.maxMeetingDurationSeconds
        let tierSnapshot = activePlanTier
        Task {
            do {
                if let maxSeconds = maxAllowedDuration {
                    let asset = AVURLAsset(url: sourceURL)
                    let cmDuration = try await asset.load(.duration)
                    let fileSeconds = CMTimeGetSeconds(cmDuration)
                    if fileSeconds.isFinite && fileSeconds > (maxSeconds + 5.0) {
                        let maxMins = Int(maxSeconds / 60.0)
                        self.isBusy = false
                        self.modelProgress = nil
                        let upgradeHint = (tierSnapshot == .starter)
                            ? "Register a Free Account for 1-hour files, or unlock Lifetime Pro."
                            : "Unlock Lifetime Pro for unlimited time."
                        self.openLicensePreferences(
                            message: "Audio file is \(TranscriptSegmentRecord.formatTimestamp(fileSeconds)) (max \(maxMins) min on \(tierSnapshot.displayName)). \(upgradeHint)"
                        )
                        self.pillController.update(viewModel: self)
                        return
                    }
                }
                var savedName: String? = nil
                if storagePref != .ramOnly {
                    let attrs = try? FileManager.default.attributesOfItem(atPath: sourceURL.path)
                    let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                    // Copy imported file into Recordings if reasonably sized (< 500 MB) for Studio playback
                    if fileSize > 0 && fileSize <= 500 * 1024 * 1024 {
                        try FileManager.default.createDirectory(at: recordingsDirectory, withIntermediateDirectories: true)
                        let copiedName = "import-\(UUID().uuidString.prefix(8))-\(sourceURL.lastPathComponent)"
                        let destURL = recordingsDirectory.appendingPathComponent(copiedName)
                        if (try? FileManager.default.copyItem(at: sourceURL, to: destURL)) != nil {
                            savedName = copiedName
                        }
                    }
                }

                let stitched = try await mossService.transcribeAudioFileStreaming(
                    url: sourceURL,
                    choice: chosen
                ) { [weak self] fraction, message in
                    Task { @MainActor in
                        guard let self else { return }
                        self.modelProgress = fraction
                        self.statusHeadline = message
                        self.pillController.update(viewModel: self)
                    }
                }

                self.isModelWarmInRAM = true
                self.refreshModelCacheState()

                guard stitched.hadAudibleSpeech, !stitched.plainText.isEmpty else {
                    if let savedName {
                        try? FileManager.default.removeItem(at: recordingsDirectory.appendingPathComponent(savedName))
                    }
                    self.isBusy = false
                    self.modelProgress = nil
                    self.showTransientToast("No audible speech found in file")
                    return
                }

                self.finishSession(
                    stitched: stitched,
                    mode: .systemOnly,
                    audioFileName: savedName,
                    customTitle: sourceURL.deletingPathExtension().lastPathComponent,
                    pasteMode: self.pasteBehavior,
                    precision: chosen
                )
            } catch {
                self.isBusy = false
                self.modelProgress = nil
                self.errorMessage = error.localizedDescription
                self.statusHeadline = "File Import Failed"
                self.statusDetail = error.localizedDescription
                self.pillController.update(viewModel: self)
            }
        }
    }

    // MARK: - Session Management

    private func finishSession(
        stitched: StitchedTranscriptionResult,
        mode: CaptureSourceMode,
        audioFileName: String?,
        customTitle: String?,
        pasteMode: PasteBehavior,
        precision: MossPrecisionChoice
    ) {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, h:mm a"
        let defaultTitle = "\(mode.title) • \(formatter.string(from: Date()))"

        let session = RecordingSession(
            title: customTitle ?? defaultTitle,
            captureMode: mode,
            audioFileName: audioFileName,
            durationSeconds: stitched.durationSeconds,
            plainText: stitched.plainText.trimmingCharacters(in: .whitespacesAndNewlines),
            rawMossOutput: stitched.rawOutput,
            segments: stitched.segments,
            processingSeconds: stitched.processingSeconds,
            realtimeThroughput: stitched.realtimeThroughput,
            modelVariant: precision.rawValue.uppercased()
        )

        sessions.insert(session, at: 0)
        sessions.sort { $0.createdAt > $1.createdAt }
        saveHistory()
        LicenseManager.recordCompletedMeeting()
        refreshQuotaCounters()

        isBusy = false
        modelProgress = nil

        let speakerCount = max(1, session.uniqueSpeakers.count)
        let speedString = String(format: "%.1f× real-time", session.realtimeThroughput)
        statusHeadline = "Done (\(speakerCount) speaker\(speakerCount == 1 ? "" : "s"))"
        statusDetail = "Processed in \(String(format: "%.1fs", session.processingSeconds)) (\(speedString))"

        let outputText = session.clipboardSummaryText
        if !outputText.isEmpty {
            switch pasteMode {
            case .saveOnly:
                showTransientToast("Saved to Transcript Studio")
            case .copyOnly:
                AutoPasteService.copyToClipboard(outputText)
                showTransientToast("Saved & copied to clipboard")
            }
        } else {
            showTransientToast("No speech detected in recording")
        }

        if autoGenerateGeminiNotes && activePlanTier.allowsAICLI && session.durationSeconds >= 30 && !session.plainText.isEmpty {
            generateGeminiNotes(for: session.id)
        }
    }

    // MARK: - AI CLI Notes & Custom Prompt Templates (Antigravity `agy` / Gemini / Ollama)

    var resolvedNotesCLIPath: String? {
        GeminiCLIService.resolveBinary(for: notesCLIProvider)
    }

    private func savePromptTemplates() {
        if let data = try? JSONEncoder().encode(promptTemplates) {
            UserDefaults.standard.set(data, forKey: "yaplite.promptTemplates")
        }
    }

    var defaultPromptTemplate: PromptTemplate {
        promptTemplates.first(where: { $0.id == defaultPromptID })
            ?? promptTemplates.first
            ?? PromptTemplate.builtInTemplates[0]
    }

    func activePrompt(for session: RecordingSession) -> PromptTemplate {
        if let activeID = session.activePromptID,
           let match = promptTemplates.first(where: { $0.id == activeID }) {
            return match
        }
        return defaultPromptTemplate
    }

    func selectPrompt(for sessionID: UUID, promptID: String) {
        guard let idx = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        // Preserve any legacy single-output notes under defaultPromptID before switching
        if sessions[idx].promptOutputs == nil, let legacy = sessions[idx].geminiNotes, !legacy.isEmpty {
            let initialKey = sessions[idx].activePromptID ?? defaultPromptID
            sessions[idx].promptOutputs = [initialKey: legacy]
        }
        sessions[idx].activePromptID = promptID
        if let existing = sessions[idx].output(for: promptID, defaultPromptID: defaultPromptID) {
            sessions[idx].geminiNotes = existing
        }
        saveHistory()
    }

    @discardableResult
    func createCustomPrompt(
        name: String = "Custom Format",
        prompt: String = ""
    ) -> PromptTemplate {
        guard ensureCustomPromptsAllowedOrReport() else {
            return defaultPromptTemplate
        }
        let newTemplate = PromptTemplate(
            id: "custom-\(UUID().uuidString)",
            name: name,
            prompt: prompt,
            isBuiltIn: false
        )
        promptTemplates.append(newTemplate)
        selectedPreferencesPromptID = newTemplate.id
        return newTemplate
    }

    func updatePrompt(id: String, name: String? = nil, prompt: String? = nil) {
        guard activePlanTier.allowsCustomPrompts,
              let idx = promptTemplates.firstIndex(where: { $0.id == id })
        else { return }
        if let name {
            promptTemplates[idx].name = name
        }
        if let prompt {
            promptTemplates[idx].prompt = prompt
        }
    }

    func resetBuiltInPrompt(id: String) {
        guard activePlanTier.allowsCustomPrompts,
              let factory = PromptTemplate.factoryPrompt(for: id),
              let idx = promptTemplates.firstIndex(where: { $0.id == id })
        else { return }
        promptTemplates[idx].prompt = factory
    }

    func deleteCustomPrompt(id: String) {
        guard activePlanTier.allowsCustomPrompts,
              let idx = promptTemplates.firstIndex(where: { $0.id == id && !$0.isBuiltIn })
        else { return }
        promptTemplates.remove(at: idx)
        if defaultPromptID == id {
            defaultPromptID = PromptTemplate.meetingNotesID
        }
        if selectedPreferencesPromptID == id {
            selectedPreferencesPromptID = defaultPromptID
        }
    }

    func generatePromptFromExample(
        exampleOutput: String,
        targetPromptID: String,
        onComplete: (() -> Void)? = nil
    ) {
        let trimmed = exampleOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSynthesizingPrompt else { return }
        guard let template = promptTemplates.first(where: { $0.id == targetPromptID }) else { return }
        guard ensureAICLIAllowedOrReport() else { return }

        errorMessage = nil
        isSynthesizingPrompt = true

        let providerSnapshot = notesCLIProvider
        let modelSnapshot = geminiModelOverride
        let nameSnapshot = template.name

        Task {
            do {
                let synthesized = try await GeminiCLIService.synthesizePromptFromExample(
                    exampleOutput: trimmed,
                    templateName: nameSnapshot,
                    provider: providerSnapshot,
                    modelOverride: modelSnapshot
                )
                self.isSynthesizingPrompt = false
                if let idx = self.promptTemplates.firstIndex(where: { $0.id == targetPromptID }) {
                    self.promptTemplates[idx].prompt = synthesized
                }
                self.showTransientToast("Generated reusable prompt from example")
                onComplete?()
            } catch {
                self.isSynthesizingPrompt = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func generateGeminiNotes(for sessionID: UUID, promptID: String? = nil) {
        guard !summarizingSessionIDs.contains(sessionID),
              let session = sessions.first(where: { $0.id == sessionID })
        else { return }
        guard ensureAICLIAllowedOrReport() else { return }

        let chosenTemplate: PromptTemplate
        if let promptID, let found = promptTemplates.first(where: { $0.id == promptID }) {
            chosenTemplate = found
            selectPrompt(for: sessionID, promptID: found.id)
        } else {
            chosenTemplate = activePrompt(for: session)
            selectPrompt(for: sessionID, promptID: chosenTemplate.id)
        }

        let refreshedSession = sessions.first(where: { $0.id == sessionID }) ?? session

        errorMessage = nil
        summarizingSessionIDs.insert(sessionID)

        let providerSnapshot = notesCLIProvider
        let promptSnapshot = chosenTemplate.prompt
        let templateIDSnapshot = chosenTemplate.id
        let templateNameSnapshot = chosenTemplate.name
        let modelSnapshot = geminiModelOverride

        Task {
            do {
                let notes = try await GeminiCLIService.generateNotes(
                    for: refreshedSession,
                    provider: providerSnapshot,
                    prompt: promptSnapshot,
                    modelOverride: modelSnapshot
                )
                self.summarizingSessionIDs.remove(sessionID)
                if let idx = self.sessions.firstIndex(where: { $0.id == sessionID }) {
                    var outputs = self.sessions[idx].promptOutputs ?? [:]
                    outputs[templateIDSnapshot] = notes
                    self.sessions[idx].promptOutputs = outputs
                    self.sessions[idx].activePromptID = templateIDSnapshot
                    self.sessions[idx].geminiNotes = notes
                    self.sessions[idx].geminiGeneratedAt = Date()
                    self.saveHistory()
                }
                self.showTransientToast("\(templateNameSnapshot) ready")
            } catch {
                self.summarizingSessionIDs.remove(sessionID)
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func renameSpeaker(sessionID: UUID, speakerId: String, newName: String) {
        guard let idx = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            sessions[idx].speakerAliases.removeValue(forKey: speakerId)
        } else {
            sessions[idx].speakerAliases[speakerId] = trimmed
        }
        saveHistory()
    }

    func renameSession(sessionID: UUID, newTitle: String) {
        guard let idx = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        sessions[idx].title = trimmed
        saveHistory()
    }

    func deleteSession(_ session: RecordingSession) {
        if playingSessionID == session.id {
            stopPlayback()
        }
        if let file = session.audioFileName {
            let url = recordingsDirectory.appendingPathComponent(file)
            try? FileManager.default.removeItem(at: url)
        }
        sessions.removeAll { $0.id == session.id }
        if selectedSessionID == session.id {
            selectedSessionID = sessions.first?.id
        }
        saveHistory()
    }

    // MARK: - Playback

    func togglePlayback(for session: RecordingSession) {
        if playingSessionID == session.id {
            stopPlayback()
            return
        }
        stopPlayback()
        guard let fileName = session.audioFileName else { return }
        let url = recordingsDirectory.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return }

        do {
            let player = try AVAudioPlayer(contentsOf: url)
            player.prepareToPlay()
            player.play()
            audioPlayer = player
            playingSessionID = session.id
        } catch {
            errorMessage = "Audio playback failed: \(error.localizedDescription)"
        }
    }

    func stopPlayback() {
        audioPlayer?.stop()
        audioPlayer = nil
        playingSessionID = nil
    }

    func revealAudioInFinder(for session: RecordingSession) {
        guard let fileName = session.audioFileName else { return }
        let url = recordingsDirectory.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - Helpers

    func refreshModelCacheState() {
        isModelCached = MossEngineService.isCachedLocally(mossPrecision)
        isModelWarmInRAM = (mossService.currentLoadedVariant == mossPrecision)
    }

    private func startMeterTimer() {
        stopMeterTimer()
        meterTimer = Timer.scheduledTimer(withTimeInterval: 0.06, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isRecording else { return }
                let levels = self.captureEngine.currentLevels
                self.micLevel = levels.mic
                self.systemLevel = levels.system
                self.recordingElapsed = levels.elapsed

                if let maxSeconds = self.activePlanTier.maxMeetingDurationSeconds,
                   levels.elapsed >= maxSeconds {
                    let maxMins = Int(maxSeconds / 60.0)
                    let hint = (self.activePlanTier == .starter)
                        ? "Register a Free Account for 1-hour meetings, or unlock Lifetime Pro."
                        : "Unlock Lifetime Pro for unlimited time."
                    self.errorMessage = "Reached \(maxMins)-minute \(self.activePlanTier.displayName) cap. Saving recording now. \(hint)"
                    self.stopAndTranscribe()
                    return
                }

                let stats = self.captureEngine.systemTapStats
                if self.captureMode.usesSystemAudio,
                   levels.elapsed > 3.0,
                   stats.framesCaptured > 16_000,
                   stats.nonSilentFrames == 0,
                   self.permissionBanner == nil {
                    self.permissionBanner = "System audio tap is receiving silence. Play audio or grant OO Brief System Audio Recording permission in System Settings."
                }
            }
        }
    }

    private func stopMeterTimer() {
        meterTimer?.invalidate()
        meterTimer = nil
    }

    private func showTransientToast(_ message: String) {
        toastMessage = message
        pillController.update(viewModel: self)
        Task {
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if self.toastMessage == message {
                self.toastMessage = nil
                self.pillController.update(viewModel: self)
            }
        }
    }

    private func migrateLegacyAppSupportIfNeeded() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: appSupportDirectory.path) {
            if fm.fileExists(atPath: legacyYapLiteSupportDirectory.path) {
                try? fm.moveItem(at: legacyYapLiteSupportDirectory, to: appSupportDirectory)
            } else if fm.fileExists(atPath: legacyAppSupportDirectory.path) {
                try? fm.moveItem(at: legacyAppSupportDirectory, to: appSupportDirectory)
            }
        }
    }

    private func loadHistory() {
        guard FileManager.default.fileExists(atPath: historyFileURL.path),
              let data = try? Data(contentsOf: historyFileURL),
              let decoded = try? JSONDecoder().decode([RecordingSession].self, from: data)
        else {
            return
        }
        sessions = decoded.sorted { $0.createdAt > $1.createdAt }
        selectedSessionID = nil
    }

    private func saveHistory() {
        do {
            try FileManager.default.createDirectory(at: appSupportDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(sessions)
            try data.write(to: historyFileURL, options: .atomic)
        } catch {
            // Non-fatal persistence failure
        }
    }
}
