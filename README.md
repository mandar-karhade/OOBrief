# OO Brief

**Every Call. Every Speaker. Zero Cloud.**

Smallest local macOS meeting assistant with `~1 GB` native speaker diarization, custom briefs, and global Read Aloud (`⌥ S`). Apple-notarized and part of the [**OnlyOffline**](https://www.onlyoffline.org/oobrief/) suite.

![OO Brief Studio showing compact session table, speaker-labeled transcript, and live recording pill](docs/oobrief-preview.png)

| Capture & Model (`~1 GB` Diarizer + Kokoro Voices) | Prompts & AI ("Show, Don't Prompt" + Existing CLIs) |
| :---: | :---: |
| ![Capture & Model Preferences](docs/oobrief-settings-capture.png) | ![Prompts & AI Preferences](docs/oobrief-settings-prompts.png) |

## Install (macOS 15+ Apple Silicon)

**Via Homebrew:**

```bash
brew install --cask onlyoffline-org/tap/oobrief
```

**Direct Download (Apple Notarized `.dmg`):**
- [**Download OOBrief-1.0.0-arm64.dmg**](https://github.com/onlyoffline-org/OOBrief/releases/latest/download/OOBrief-1.0.0-arm64.dmg)
- [**Website & Plans (`onlyoffline.org/oobrief`)**](https://www.onlyoffline.org/oobrief/)

---

## Why OO Brief

| Capability | OO Brief | Cloud Call Bots (Otter, Fireflies) | Cloud Desktop Recorders (Granola) |
| :--- | :--- | :--- | :--- |
| Joins your call as a visible bot | **Never** | Yes | No |
| Audio & transcript stay on your Mac | **100% On-Device** | Uploaded to vendor cloud | Uploaded to vendor cloud |
| Automatic multi-speaker labels | **Local Apple Silicon** | Cloud only | Limited or cloud |
| Speak selected text anywhere (`⌥ S`) | **Included (Offline)** | No | No |
| Auditable open-source code | **Yes (`GPLv3`)** | Closed source | Closed source |
| Pricing | **`$0` Free / `$12` Once** | `$18-$30` / month | `$18` / month |

---

## Highlights

1. **Native macOS System Audio + Mic Capture (`⌥ Space`)**: Captures system sound and your microphone via `ScreenCaptureKit`. **No virtual audio drivers and no meeting bots.**
   - **Hold & release** (`≥ 0.45s`) for quick voice notes.
   - **Quick tap** to latch recording for longer meetings, then tap again to finish and save straight into **OO Brief Studio**.
2. **Local Multi-Speaker Diarization**: Separates who spoke, when, and what in a single local pass on Apple Silicon (`~1.0 GB` RAM), stitching 30-minute rolling windows with 60-second overlaps across 10+ hour calls.
3. **Speak Selected Text Anywhere (`⌥ S`)**: Highlight text in any macOS app and press `⌥ S` (or right-click *Services -> Speak with OO Brief*) to listen offline with natural Kokoro-82M voices (**Heart** and **Bella**) using a 15-second unbroken context window and live `0.9x-1.5x` speed control.
4. **Show, Don't Prompt + Existing AI Subscriptions**: Switch between built-in output formats (*Meeting Notes*, *Clean Prose*, *Follow-Up Email*, *Technical Spec*) per recording, or paste one example of notes you already like to create a reusable template powered by your existing **Gemini** (`agy`), **OpenAI Codex** (`codex`), or **Claude** (`claude`) subscription.
5. **Zero Background Network on Launch**: Automatic update checks default to **OFF**. Recordings stream directly to disk as 16 kHz mono AAC `.m4a` (~**16 MB / hour**), or **0 MB Audio-Free** mode, stored in `~/Library/Application Support/OOBrief/`.

---

## Plans & Licensing (`onlyoffline.org/oobrief`)

- **Starter (`$0`, No Email / No Account):** **30 minutes per meeting**, **2 meetings/week**, local speaker transcripts, Markdown export, and global `⌥ S` Read Aloud.
- **Free Account (`$0`, 1 Mac per Email):** Enter your email once in *Preferences -> License* (or at [onlyoffline.org/oobrief](https://www.onlyoffline.org/oobrief/)) to unlock **1-hour meetings**, **50 meetings/month**, **system sound capture**, and **custom prompt management**.
- **Lifetime Pro (`$12 + tax` Early Supporter, 1 Mac):** Unlocks **unlimited meeting length**, **unlimited meetings**, and **direct execution with your existing Gemini, Codex, or Claude subscription**.

---

## Build from Source

Requires macOS 15+ on Apple Silicon and Xcode (with Metal toolchain: `xcodebuild -downloadComponent MetalToolchain`).

```bash
git clone https://github.com/onlyoffline-org/OOBrief.git
cd OOBrief

# Build release OOBrief.app bundle + distributable DMG
make dmg

# Launch OO Brief
open dist/OOBrief.app
```
