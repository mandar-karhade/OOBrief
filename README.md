# OO Brief

Part of the [**OnlyOffline**](https://onlyoffline.org/oobrief) suite (`OO Professional`) — a lightweight (~5K LOC), zero-subscription, bot-free macOS call recorder, single-pass Apple Silicon speaker diarizer, and custom brief generator:

1. **Native macOS System Audio + Mic Capture** — Uses macOS Core Audio Process Taps (`AudioHardwareCreateProcessTap`) + `AVAudioEngine` directly. **No BlackHole drivers and no meeting bots.**
2. **Single-Pass Unified ASR + Speaker Diarization** — Powered by **`MOSS-Transcribe-Diarize 0.9B`** running natively on Apple Silicon GPU via **MLX Swift** (`int5` ~1.0 GB or `int8` ~1.4 GB). Outputs text, timestamps, and speaker tags (`S01`, `S02`, …) in one forward pass.
3. **Global Shortcut (`⌥ Space`)** — Trigger recording from anywhere on macOS:
   - **Hold & release** (`≥ 0.45s`) for quick voice notes
   - **Quick tap** to latch recording for longer meetings/calls, then tap again to finish and save straight into **OO Brief Studio**.
4. **Custom Prompt Templates ("Show, Don't Prompt") + Universal CLI Engine** — Switch between built-in output formats (*Meeting Notes*, *Clean Prose*, *Follow-Up Email*, *Technical Spec*) per recording without losing previous outputs, or paste an example of any "good output" you love and let **OO Brief** reverse-engineer a reusable, editable prompt template via **Claude Code (`claude`)**, **OpenAI Codex (`codex`)**, **Gemini (`gemini`)**, **Antigravity (`agy`)**, or 100% offline **Ollama (`ollama`)**.

## Build & Run

Requires macOS 15+ on Apple Silicon and Xcode (with Metal toolchain: `xcodebuild -downloadComponent MetalToolchain`).

```bash
git clone https://github.com/mandar-karhade/OOBrief.git
cd OOBrief

# Build release OOBrief.app bundle + distributable DMG
make dmg

# Launch OO Brief in the macOS menu bar
open dist/OOBrief.app
```

## Plans & Licensing (`onlyoffline.org/oobrief`)

- **Starter (`$0` — No Email / No Account):** Record & diarize locally up to **30 minutes per meeting**, **2 meetings/week** (`10/month`).
- **Free Account (`$0` — Verified Email Magic Link):** Enter your email once in *Preferences → License* (or at `onlyoffline.org/oobrief`) to unlock **1-hour meetings × 50 meetings/month**.
- **Lifetime Pro (`$12 + tax` Early Supporter One-Time):** Unlocks **unlimited multi-hour meeting length**, **unlimited meetings**, and **AI CLI Notes + Custom Example-to-Prompt Templates** (`claude`, `codex`, `gemini`, `agy`, `ollama`) with an offline-verified Ed25519 serial key (`OOB1-…` or `oobrief://activate?key=…`—no account required).

## Storage, Privacy & 10+ Hour Recording Support

- **Zero Background Network by Default:** Automatic update checks default to **OFF** (manual 1-click check in *Preferences → License*), and cached `MOSS` weights load directly from disk without opening network sockets.
- **Streaming Compressed `.m4a` Storage:** Recordings stream directly to disk as 16 kHz mono AAC `.m4a` (~**16 MB / hour**, or ~**160 MB for 10 hours**), or **0 MB RAM-Only** mode.
- **10+ Hour Rolling Windows:** Bounded **30-minute windows** with **60-second overlaps** stitch speaker IDs (`S01`, `S02`, …) seamlessly across multi-hour calls.
- **Session history & recordings:** `~/Library/Application Support/OOBrief/`
