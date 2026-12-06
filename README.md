# MandarinLive 🎧🇨🇳

**Real-time Mandarin system audio transcription, tone-colored Pinyin, and multi-engine translation for macOS.**

Learn Mandarin naturally while watching YouTube, Netflix, Bilibili, podcasts, or livestreams on your Mac — **no microphone and no virtual audio drivers (like BlackHole) required**.

---

## ✨ Why MandarinLive?

- **Direct System Audio Capture** — Taps your Mac's internal audio output directly via macOS `ScreenCaptureKit`. Choose **All System Audio** or isolate a **specific app** (e.g. Chrome, Safari, VLC).
- **Live Ruby Pinyin & Tone Colors** — Automatically segments Mandarin words (`NaturalLanguage`) and renders tone-marked Pinyin directly above each word, color-coded by tone:
  - 🔴 **1st Tone** (Flat)
  - 🟢 **2nd Tone** (Rising)
  - 🔵 **3rd Tone** (Dipping)
  - 🟠 **4th Tone** (Falling)
  - ⚪ **5th / Neutral Tone**
- **Always-on-Top Floating Subtitle HUD** — Toggle **Floating Subtitles** to overlay a translucent, resizable subtitle bar right on top of your video player (even across Spaces and full-screen apps).
- **Flexible Translation Engine + Automatic Fallback** — Pick the translator that fits your workflow:
  - **Apple Translation** — Fast, private, on-device offline translation.
  - **AI API** — Connect OpenAI-compatible endpoints (OpenAI, DeepSeek, OpenRouter, Groq), **Google Gemini**, or **Anthropic Claude**.
  - **Local LLM** — Run 100% locally via **Ollama**, **LM Studio**, or any custom OpenAI-compatible local server (with built-in model discovery).
  - **Automatic Fallback** — Configure a backup engine (e.g. *Local LLM → Apple Translation* or *AI API → Apple Translation*) so subtitles never stall if an API times out or goes offline.
- **Study & Anki Export** — Star any sentence to save it to **Saved Phrases**, click any word to copy it, or export your saved list as **TSV** (`Chinese \t Pinyin \t Translation`) for one-click Anki flashcard import.
- **Simplified & Traditional Support** — Switch between `简体 zh-CN` and `繁體 zh-TW` at any time.

---

## 💻 Requirements

- **macOS 15.0 (Sequoia)** or later (Apple Silicon / Intel)
- **Permissions** (prompted on first launch):
  - **Screen & System Audio Recording** — Required by macOS `ScreenCaptureKit` to capture desktop audio.
  - **Speech Recognition** — Used by Apple Speech to transcribe Mandarin audio.

---

## 📦 Installation

### Option 1: Install from `.dmg`
1. Download `MandarinLive-1.0.0.dmg` (or build it with `./build_dmg.sh`).
2. Open the `.dmg` and drag **MandarinLive.app** into **Applications**.
3. **First launch (unsigned/ad-hoc build):** Right-click `MandarinLive.app` in Applications → **Open** (or allow it in **System Settings → Privacy & Security**) so macOS Gatekeeper lets it run.

### Option 2: Build from Source
```bash
git clone https://github.com/Kiritoodomoru/MandarinLive.git
cd MandarinLive

# Build MandarinLive.app
./build_app.sh

# (Optional) Package into build/MandarinLive-1.0.0.dmg
./build_dmg.sh
```

---

## 🚀 Quick Start

1. Play any Mandarin video, drama, or podcast on your Mac.
2. Open **MandarinLive** and click **Listen to System Audio**.
3. Pick **All System Audio** or a specific app from the source dropdown.
4. *(Optional)* Click **Floating Subtitles** to float the subtitle bar over your video.
5. *(Optional)* Click the **⚙️** icon next to the translation service picker to configure **AI API**, **Local LLM**, and **Fallback** routing.
