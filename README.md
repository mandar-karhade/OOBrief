# YapLite

A lightweight (~4K LOC), 100% local, zero-account, zero-subscription, zero-telemetry macOS menu-bar dictation & meeting diarization app built natively for Apple Silicon:

1. **Native macOS System Audio + Mic Capture** — Uses macOS Core Audio Process Taps (`AudioHardwareCreateProcessTap`) + `AVAudioEngine` directly. **No BlackHole or virtual loopback drivers needed.**
2. **Single-Pass Unified ASR + Speaker Diarization** — Powered by **`MOSS-Transcribe-Diarize 0.9B`** running natively on Apple Silicon GPU via **MLX Swift** (`int5` ~1.0 GB or `int8` ~1.4 GB). Outputs text, timestamps, and speaker tags (`S01`, `S02`, …) in one forward pass.
3. **Wispr-Style Workflow** — Press `⌥ Space` (customizable) from any app:
   - **Hold & release** (`≥ 0.45s`) for push-to-talk
   - **Quick tap** to latch recording for longer meetings/calls, then tap again to finish
   - Smart auto-pastes plain text at your cursor when 1 speaker is detected, or speaker-labeled lines when 2+ speakers are detected.
4. **Antigravity CLI (`agy`) Notes, Takeaways & Reminders** — 1-click (or automatic for recordings ≥ 30s) invokes your signed-in **`agy`** CLI (`~/.local/bin/agy --output-format text --disable-slash-commands --print=...`) to generate a structured **TL;DR**, **Key Takeaways**, **Topic Notes with `[mm:ss]` anchors**, **Decisions**, **`- [ ]` Action Items**, and **Reminders / Open Loops** side-by-side in **Transcript Studio** (also supports switching to local `ollama` or `gemini` in Preferences).

## Build & Run

Requires macOS 15+ on Apple Silicon and Xcode (with Metal toolchain: `xcodebuild -downloadComponent MetalToolchain`).

```bash
git clone https://github.com/mandar-karhade/YapLite.git
cd YapLite

# Build release YapLite.app bundle (includes compiled mlx.metallib)
make app

# Launch YapLite in the macOS menu bar
open dist/YapLite.app
```

## macOS Permissions (First Run)

- **Microphone:** Prompted automatically when recording with *System Audio + Mic* or *Mic Only*.
- **System Audio Recording:** Prompted automatically when tapping system audio (`NSAudioCaptureUsageDescription`). If system audio delivers silence, enable **YapLite** under *System Settings → Privacy & Security → Screen & System Audio Recording*.
- **Accessibility *(Optional)*:** Needed only if you want YapLite to simulate `⌘V` at your cursor automatically; otherwise transcripts are still copied straight to your clipboard and saved in **Transcript Studio**.

## Storage, Privacy & 10+ Hour Recording Support

- **Zero Telemetry:** Loads cached model weights directly from disk via `MossMLXModel.fromDirectory(...)` without opening network sockets, and sets `DO_NOT_TRACK=1`, `HF_HUB_DISABLE_TELEMETRY=1`, and `OTEL_SDK_DISABLED=true`.
- **Streaming Compressed `.m4a` Storage:** Recordings stream directly to disk as 16 kHz mono AAC `.m4a` (~**16 MB / hour**, or ~**160 MB for 10 hours**). You can also switch **Audio Disk Storage** in *Preferences* to **0 MB (RAM-only / transcripts only)** or lossless `.wav`.
- **10+ Hour Rolling Windows:** Both live capture and imported audio files process in bounded **30-minute windows** (cutting at natural silence dips) with **60-second overlaps** that automatically stitch speaker IDs (`S01`, `S02`, …) across windows. During multi-hour recordings, completed 30-minute windows transcribe in the background while capture continues.
- **Silence & Refusal Guard:** Silent/muted recordings are caught before GPU inference so dead mics never trigger empty model hallucinations.
- **Model cache:** `~/Library/Caches/qwen3-speech/models/aufklarer/MOSS-Transcribe-Diarize-0.9B-MLX-5bit/`
- **Session history & recordings:** `~/Library/Application Support/YapLite/`
