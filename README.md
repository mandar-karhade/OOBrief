# OO Brief

Part of the [**OnlyOffline**](https://onlyoffline.org/oobrief) suite (`OO Professional`). A lightweight, zero-subscription, bot-free macOS call recorder, speaker diarizer, and custom brief generator:

1. **Native macOS System Audio + Mic Capture**: Records system audio and your microphone directly on macOS. **No virtual audio drivers and no meeting bots.**
2. **Local Speaker Labels**: Separates who spoke, when, and what in a single local pass on Apple Silicon (`~1.0 GB` memory), keeping speaker labels consistent across 10+ hour calls.
3. **Global Shortcut (`⌥ Space`)**: Trigger recording from anywhere on macOS:
   - **Hold & release** (`≥ 0.45s`) for quick voice notes
   - **Quick tap** to latch recording for longer meetings/calls, then tap again to finish and save straight into **OO Brief Studio**.
4. **Show, Don't Prompt + Existing AI Subscriptions**: Switch between built-in output formats (*Meeting Notes*, *Clean Prose*, *Follow-Up Email*, *Technical Spec*) per recording without losing previous outputs, or paste one example of notes you like to create a reusable template powered by your existing **Gemini** (`agy`), **OpenAI Codex** (`codex`), or **Claude** (`claude`) subscription.
5. **Speak Selected Text Anywhere (`⌥ S`)**: Highlight text in any macOS app and press `⌥ S` (or right-click *Services → Speak with OO Brief*) to listen locally with natural on-device voices (**Heart** and **Bella**).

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

- **Starter (`$0`, No Email / No Account):** Record locally up to **30 minutes per meeting**, **2 meetings/week**, with local speaker transcripts and Markdown export.
- **Free Account (`$0`, 1 Mac per Email):** Enter your email once in *Preferences → License* (or at `onlyoffline.org/oobrief`) to unlock **1-hour meetings**, **50 meetings/month**, **system sound capture**, and **custom prompt management**.
- **Lifetime Pro (`$12 + tax` Early Supporter, 1 Mac):** Unlocks **unlimited meeting length**, **unlimited meetings**, and **direct execution with your existing Gemini, Codex, or Claude subscription**.

## Storage, Privacy & 10+ Hour Recording Support

- **Zero Background Network by Default:** Automatic update checks default to **OFF** (manual 1-click check in *Preferences → License*).
- **Streaming Compressed `.m4a` Storage:** Recordings stream directly to disk as 16 kHz mono AAC `.m4a` (~**16 MB / hour**), or **0 MB Audio-Free** mode.
- **10+ Hour Rolling Windows:** Bounded **30-minute windows** with **60-second overlaps** stitch speaker labels seamlessly across multi-hour calls.
- **Session history & recordings:** `~/Library/Application Support/OOBrief/`
