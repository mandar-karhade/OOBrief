# YapLite

A lightweight (~4K LOC), 100% local, zero-account, zero-subscription, zero-telemetry macOS menu-bar audio recorder & meeting diarizer built natively for Apple Silicon:

1. **Native macOS System Audio + Mic Capture** — Uses macOS Core Audio Process Taps (`AudioHardwareCreateProcessTap`) + `AVAudioEngine` directly. **No BlackHole or virtual loopback drivers needed.**
2. **Single-Pass Unified ASR + Speaker Diarization** — Powered by **`MOSS-Transcribe-Diarize 0.9B`** running natively on Apple Silicon GPU via **MLX Swift** (`int5` ~1.0 GB or `int8` ~1.4 GB). Outputs text, timestamps, and speaker tags (`S01`, `S02`, …) in one forward pass.
3. **Global Shortcut (`⌥ Space`)** — Trigger recording from anywhere on macOS:
   - **Hold & release** (`≥ 0.45s`) for quick voice notes
   - **Quick tap** to latch recording for longer meetings/calls, then tap again to finish and save straight into **Transcript Studio**.
4. **Custom Prompt Templates ("Show, Don't Prompt") + Universal CLI Engine** — Switch between built-in output formats (*Meeting Notes*, *Clean Prose*, *Follow-Up Email*, *Technical Spec*) per recording without losing previous outputs, or paste an example of any "good output" you love and let YapLite reverse-engineer a reusable, editable prompt template via the AI CLI you already have signed in: **Claude Code (`claude`)**, **OpenAI Codex (`codex`)**, **Gemini (`gemini`)**, **Antigravity (`agy`)**, or 100% offline **Ollama (`ollama`)**.

## Build & Run

Requires macOS 15+ on Apple Silicon and Xcode (with Metal toolchain: `xcodebuild -downloadComponent MetalToolchain`).

```bash
git clone https://github.com/mandar-karhade/YapLite.git
cd YapLite

# Build release YapLite.app bundle + distributable DMG
make dmg

# Launch YapLite in the macOS menu bar
open dist/YapLite.app
```

## Plans & Licensing

- **Starter (`$0` — No Email / No Account):** Record & diarize locally up to **30 minutes per meeting**, **2 meetings/week** (`10/month`).
- **Free Account (`$0` — Verified Email Magic Link):** Enter your email once in *Preferences → License* (or on the web) to unlock **1-hour meetings × 50 meetings/month**.
- **Lifetime Pro (One-Time License):** Unlocks **unlimited multi-hour meeting length**, **unlimited meetings**, and **AI CLI Notes + Custom Example-to-Prompt Templates** (`claude`, `codex`, `gemini`, `agy`, `ollama`) with an offline-verified Ed25519 serial key (`YAP1-…` or `yaplite://activate?key=…`—no account required). See [docs/LICENSING.md](docs/LICENSING.md) and [cloudflare-licensing/](cloudflare-licensing/).

## macOS Permissions (First Run)

- **Microphone:** Prompted automatically when recording with *System Audio + Mic* or *Mic Only*.
- **System Audio Recording:** Prompted automatically when tapping system audio (`NSAudioCaptureUsageDescription`). If system audio delivers silence, enable **YapLite** under *System Settings → Privacy & Security → Screen & System Audio Recording*.

## Storage, Privacy & 10+ Hour Recording Support

- **Zero Telemetry:** Loads cached model weights directly from disk via `MossMLXModel.fromDirectory(...)` without opening network sockets, and sets `DO_NOT_TRACK=1`, `HF_HUB_DISABLE_TELEMETRY=1`, and `OTEL_SDK_DISABLED=true`.
- **Streaming Compressed `.m4a` Storage:** Recordings stream directly to disk as 16 kHz mono AAC `.m4a` (~**16 MB / hour**, or ~**160 MB for 10 hours**). You can also switch **Audio Disk Storage** in *Preferences* to **0 MB (RAM-only / transcripts only)** or lossless `.wav`.
- **10+ Hour Rolling Windows:** Both live capture and imported audio files process in bounded **30-minute windows** (cutting at natural silence dips) with **60-second overlaps** that automatically stitch speaker IDs (`S01`, `S02`, …) across windows. During multi-hour recordings, completed 30-minute windows transcribe in the background while capture continues.
- **Silence & Refusal Guard:** Silent/muted recordings are caught before GPU inference so dead mics never trigger empty model hallucinations.
- **Model cache:** `~/Library/Caches/qwen3-speech/models/aufklarer/MOSS-Transcribe-Diarize-0.9B-MLX-5bit/`
- **Session history & recordings:** `~/Library/Application Support/YapLite/`
