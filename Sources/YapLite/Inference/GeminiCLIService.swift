import Foundation

enum GeminiCLIError: Error, LocalizedError {
    case binaryNotFound(provider: NotesCLIProvider, hint: String)
    case emptyTranscript
    case executionFailed(provider: NotesCLIProvider, exitCode: Int32, stderr: String)
    case emptyResponse(provider: NotesCLIProvider)

    var errorDescription: String? {
        switch self {
        case .binaryNotFound(let provider, let hint):
            return "\(provider.shortName) CLI not found. \(hint)"
        case .emptyTranscript:
            return "Transcript is empty, nothing to summarize."
        case .executionFailed(let provider, let code, let stderr):
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty
                ? "\(provider.shortName) CLI exited with status \(code)."
                : "\(provider.shortName) CLI failed (\(code)): \(detail)"
        case .emptyResponse(let provider):
            return "\(provider.shortName) CLI returned an empty response."
        }
    }
}

enum GeminiCLIService {
    static let agyInstallCommand = "curl -fsSL https://antigravity.google/cli/install.sh | bash"

    static let defaultPrompt: String = """
    You are an elite executive chief-of-staff and technical note-taker. Convert the provided speech-to-text transcript into sharp, structured, high-signal Markdown notes.

    Rules:
    - Ground every single point strictly in the transcript. Never invent facts, names, owners, or deadlines.
    - Silently repair obvious speech-to-text phonetic errors using surrounding domain or technical context.
    - Write like a sharp human taking shorthand notes, with zero robotic AI filler ("In this recording", "Here is a summary", "The speakers delved into").
    - Adapt naturally to the speaker count: if 1 speaker, treat as a personal voice memo / brain dump (default owner: @Me); if 2+ speakers, attribute key stances, decisions, and tasks to specific speakers.
    - Omit any section below that genuinely has zero relevant content in the transcript rather than writing "None" filler.

    Output Format (Markdown):

    ## TL;DR
    1–3 crisp sentences capturing what this was about and the bottom-line outcome.

    ## Key Takeaways
    - High-signal insights, conclusions, metrics, or core shifts in thinking (focus on the "so what?", attributing speakers where helpful).

    ## Structured Notes
    Group the substance by **topic/theme** (not a tedious chronological play-by-play) using `### <Topic>` subheadings and tight bullets. Include `[mm:ss]` timestamp anchors from the transcript next to pivotal points so they are easy to jump back to.

    ## Decisions Made
    - Concrete choices locked in, agreed upon, or explicitly ruled out.

    ## Action Items & Next Steps
    - [ ] **<Task starting with a strong action verb>** - Owner: `@<Speaker or Me>` | Due: `<stated timeframe or TBD>`

    ## Reminders & Open Loops
    - **Reminders / Follow-ups:** Anything someone asked to remember, check later, schedule, ping someone about, or keep on radar (include dates/times if mentioned).
    - **Open Questions:** Unresolved debates, unknowns, or risks parked for later.
    """

    /// Checks whether a candidate `agy` file is a broken legacy Antigravity 1.x IDE shell wrapper
    /// pointing to a nonexistent `/Applications/Antigravity.app/Contents/Resources/app/bin/antigravity`.
    private static func isBrokenLegacyAgyWrapper(_ path: String) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attrs[.size] as? NSNumber)?.intValue,
              size < 2048,
              let text = try? String(contentsOfFile: path, encoding: .utf8)
        else {
            return false
        }
        if text.contains("/Applications/Antigravity.app/Contents/Resources/app/bin/antigravity") {
            return !FileManager.default.isExecutableFile(
                atPath: "/Applications/Antigravity.app/Contents/Resources/app/bin/antigravity"
            )
        }
        return false
    }

    static func resolveBinary(
        for provider: NotesCLIProvider,
        customPath: String? = nil
    ) -> String? {
        if let custom = customPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty,
           FileManager.default.isExecutableFile(atPath: custom) {
            return custom
        }

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let binName = provider.rawValue

        var candidates = [
            "\(home)/.local/bin/\(binName)",
            "\(home)/.antigravity/bin/\(binName)",
            "\(home)/.claude/local/\(binName)",
            "/opt/homebrew/bin/\(binName)",
            "/usr/local/bin/\(binName)",
            "\(home)/.npm-global/bin/\(binName)",
            "\(home)/.volta/bin/\(binName)",
            "\(home)/.cargo/bin/\(binName)"
        ]

        let nvmDir = "\(home)/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvmDir).sorted() {
            for v in versions.reversed() {
                candidates.append("\(nvmDir)/\(v)/bin/\(binName)")
            }
        }

        return candidates.first { candidate in
            guard FileManager.default.isExecutableFile(atPath: candidate) else { return false }
            if provider == .antigravity && isBrokenLegacyAgyWrapper(candidate) {
                return false
            }
            return true
        }
    }

    static func generateNotes(
        for session: RecordingSession,
        provider: NotesCLIProvider,
        prompt: String,
        modelOverride: String? = nil,
        customBinaryPath: String? = nil
    ) async throws -> String {
        let body = session.formattedTranscript(includeTimestamps: true).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else {
            throw GeminiCLIError.emptyTranscript
        }

        let effectivePrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? defaultPrompt
            : prompt

        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .medium
        dateFormatter.timeStyle = .short

        let metadataAndTranscript = """
        <recording_metadata>
        Title: \(session.title)
        Recorded At: \(dateFormatter.string(from: session.createdAt))
        Duration: \(TranscriptSegmentRecord.formatTimestamp(session.durationSeconds))
        Capture Mode: \(session.captureMode.title)
        Detected Speakers (\(max(1, session.uniqueSpeakers.count))): \(session.uniqueSpeakers.map { session.displayName(for: $0) }.joined(separator: ", "))
        </recording_metadata>

        <transcript>
        \(body)
        </transcript>
        """

        return try await runCLI(
            provider: provider,
            instruction: effectivePrompt,
            payload: metadataAndTranscript,
            largeFileFallbackLabel: "recording transcript",
            modelOverride: modelOverride,
            customBinaryPath: customBinaryPath
        )
    }

    /// Reverse-engineers a reusable transcript-transformation prompt from a user-supplied "good output" example.
    static func synthesizePromptFromExample(
        exampleOutput: String,
        templateName: String,
        provider: NotesCLIProvider,
        modelOverride: String? = nil,
        customBinaryPath: String? = nil
    ) async throws -> String {
        let trimmedExample = exampleOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedExample.isEmpty else {
            throw GeminiCLIError.emptyTranscript
        }

        let nameContext = templateName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Custom Output Format"
            : templateName.trimmingCharacters(in: .whitespacesAndNewlines)

        let metaInstruction = """
        You are an expert prompt architect for a speech-to-text & speaker-diarization recorder app.
        The user has pasted an example of their ideal "good output" for a template named "\(nameContext)".

        Your job: Write a clear, reusable prompt instruction that transforms ANY future diarized speech transcript into an output matching the exact structure, formatting, tone, conciseness, and conventions of the user's example.

        Strict requirements for the prompt you write:
        1. Abstract away ALL specific names, companies, dates, numbers, and facts from the example into `<angle-bracket placeholders>` so zero literal content from the example ever leaks into future outputs.
        2. Capture the exact Markdown hierarchy (headings, subheadings, bullet styles, checkboxes `- [ ]`, tables, bold labels, timestamp usage, or prose paragraphs) used in the example.
        3. Include a crisp `Rules:` section enforcing grounding strictly in the transcript, repairing obvious phonetic speech-to-text errors, matching the example's voice/brevity, and omitting sections when empty.
        4. Include an `Output Format (Markdown):` skeleton mirroring the example's layout.
        5. Output ONLY the raw reusable prompt text itself. Do NOT wrap it in triple-backtick code fences and do NOT include conversational preamble like "Here is the generated prompt:".
        """

        let payload = """
        <good_output_example>
        \(trimmedExample)
        </good_output_example>
        """

        var generated = try await runCLI(
            provider: provider,
            instruction: metaInstruction,
            payload: payload,
            largeFileFallbackLabel: "good output example",
            modelOverride: modelOverride,
            customBinaryPath: customBinaryPath
        )

        // Strip accidental outer ```markdown / ``` fences if a model still emitted them
        if generated.hasPrefix("```") {
            var lines = generated.components(separatedBy: .newlines)
            if !lines.isEmpty { lines.removeFirst() }
            if let last = lines.last, last.trimmingCharacters(in: .whitespaces) == "```" {
                lines.removeLast()
            }
            generated = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return generated
    }

    private static func runCLI(
        provider: NotesCLIProvider,
        instruction: String,
        payload: String,
        largeFileFallbackLabel: String,
        modelOverride: String? = nil,
        customBinaryPath: String? = nil
    ) async throws -> String {
        guard let binaryPath = resolveBinary(for: provider, customPath: customBinaryPath) else {
            let hint: String
            switch provider {
            case .antigravity:
                hint = "Install standalone Antigravity CLI via `\(agyInstallCommand)` and run `agy` once in terminal to sign in."
            case .claude:
                hint = "Install Claude Code (`brew install --cask claude-code` or `npm i -g @anthropic-ai/claude-code`) and run `claude` once to sign in."
            case .codex:
                hint = "Install OpenAI Codex CLI (`brew install codex` or `npm i -g @openai/codex`) and run `codex` once to sign in."
            case .gemini:
                hint = "Install `gemini` CLI in `/opt/homebrew/bin` or `~/.local/bin`."
            case .ollama:
                hint = "Install Ollama (`brew install ollama`) and pull a model (e.g. `ollama pull qwen2.5:7b`)."
            }
            throw GeminiCLIError.binaryNotFound(provider: provider, hint: hint)
        }

        let trimmedModel = modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let home = FileManager.default.homeDirectoryForCurrentUser.path

        return try await Task.detached(priority: .userInitiated) {
            let tempRunDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("yaplite-notes-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tempRunDir, withIntermediateDirectories: true)
            defer {
                try? FileManager.default.removeItem(at: tempRunDir)
            }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: binaryPath)
            process.currentDirectoryURL = tempRunDir

            var stdinPayload: String? = nil
            let codexOutputFile = tempRunDir.appendingPathComponent("codex-last-message.txt")

            switch provider {
            case .antigravity:
                var args = ["--output-format", "text", "--disable-slash-commands"]
                if !trimmedModel.isEmpty {
                    args.append(contentsOf: ["--model", trimmedModel])
                }
                if payload.utf8.count <= 180_000 {
                    let combined = "\(instruction)\n\n\(payload)"
                    args.append("--print=\(combined)")
                } else {
                    let inputFile = tempRunDir.appendingPathComponent("input.txt")
                    try payload.write(to: inputFile, atomically: true, encoding: .utf8)
                    args.append(contentsOf: ["--add-dir", tempRunDir.path])
                    let filePrompt = "Read the complete \(largeFileFallbackLabel) at \(inputFile.path) and follow these instructions strictly:\n\n\(instruction)"
                    args.append("--print=\(filePrompt)")
                }
                process.arguments = args

            case .claude:
                var args = [
                    "-p", instruction,
                    "--output-format", "text",
                    "--tools", "",
                    "--disable-slash-commands",
                    "--no-session-persistence"
                ]
                if !trimmedModel.isEmpty {
                    args.append(contentsOf: ["--model", trimmedModel])
                }
                process.arguments = args
                stdinPayload = payload

            case .codex:
                var args = [
                    "exec",
                    "--skip-git-repo-check",
                    "--ephemeral",
                    "-s", "read-only",
                    "--color", "never",
                    "-o", codexOutputFile.path
                ]
                if !trimmedModel.isEmpty {
                    args.append(contentsOf: ["-m", trimmedModel])
                }
                args.append(instruction)
                process.arguments = args
                stdinPayload = payload

            case .gemini:
                var args = ["--skip-trust", "-o", "text", "-p", instruction]
                if !trimmedModel.isEmpty {
                    args.insert(contentsOf: ["-m", trimmedModel], at: 1)
                }
                process.arguments = args
                stdinPayload = payload

            case .ollama:
                let ollamaModel = trimmedModel.isEmpty ? "qwen2.5:7b" : trimmedModel
                process.arguments = ["run", ollamaModel]
                stdinPayload = "\(instruction)\n\n\(payload)"
            }

            var env = ProcessInfo.processInfo.environment
            let extraPaths = [
                "\(home)/.local/bin",
                "\(home)/.antigravity/bin",
                "/opt/homebrew/bin",
                "/opt/homebrew/opt/node/bin",
                "/usr/local/bin",
                "\(home)/.volta/bin",
                "/usr/bin",
                "/bin",
                "/usr/sbin",
                "/sbin"
            ]
            let existingPath = env["PATH"] ?? ""
            env["PATH"] = (extraPaths + [existingPath]).filter { !$0.isEmpty }.joined(separator: ":")
            env["NO_COLOR"] = "1"
            env["DO_NOT_TRACK"] = "1"
            env["OTEL_SDK_DISABLED"] = "true"
            env["GEMINI_TELEMETRY_ENABLED"] = "false"
            env["ANONYMIZED_TELEMETRY"] = "false"
            env["HF_HUB_DISABLE_TELEMETRY"] = "1"
            process.environment = env

            let stdinPipe = Pipe()
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardInput = stdinPipe
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            try process.run()

            if let payload = stdinPayload {
                let payloadData = Data(payload.utf8)
                DispatchQueue.global(qos: .userInitiated).async {
                    stdinPipe.fileHandleForWriting.write(payloadData)
                    try? stdinPipe.fileHandleForWriting.close()
                }
            } else {
                try? stdinPipe.fileHandleForWriting.close()
            }

            let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()

            let stdoutText = String(data: outData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let stderrText = String(data: errData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            guard process.terminationStatus == 0 else {
                throw GeminiCLIError.executionFailed(
                    provider: provider,
                    exitCode: process.terminationStatus,
                    stderr: stderrText.isEmpty ? stdoutText : stderrText
                )
            }

            if provider == .codex,
               let fileText = try? String(contentsOf: codexOutputFile, encoding: .utf8)
                   .trimmingCharacters(in: .whitespacesAndNewlines),
               !fileText.isEmpty {
                return fileText
            }

            guard !stdoutText.isEmpty else {
                throw GeminiCLIError.emptyResponse(provider: provider)
            }

            return stdoutText
        }.value
    }
}
