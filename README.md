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
- **Built-in Local Qwen3 Model Manager (Ollama)** — Automatically detects your locally downloaded Ollama models (such as `qwen3:4b`), monitors server status, auto-starts `ollama serve` when needed, and lets you warm up or unload models in memory right from Settings — with instant `/no_think` mode for low-latency subtitles.
- **Selectable Sound & Speech Recognition Engine** — Switch between:
  - **Apple Speech + Local Qwen3 AI** — Captures live Mandarin audio with Apple Speech, then refines homophones, punctuation, and Traditional/Simplified script locally with your downloaded Qwen3 model.
  - **Apple Speech (On-Device)** — Pure on-device Apple Speech recognition.
  - **Local Audio Server** — Connect a local OpenAI-compatible `/v1/audio/transcriptions` server (`whisper.cpp`, `mlx-audio`, or `Qwen-Audio`).
- **Flexible Translation Engine + Automatic Fallback** — Pick the translator that fits your workflow:
  - **Local LLM (Ollama / LM Studio)** — Run 100% locally with `qwen3:4b` via Ollama's native `/api/chat` (`think: false`), LM Studio, or any OpenAI-compatible local server.
  - **Apple Translation** — Fast, private, on-device offline translation.
  - **AI API** — Connect OpenAI-compatible endpoints (OpenAI, DeepSeek, OpenRouter, Groq), **Google Gemini**, or **Anthropic Claude**.
  - **Automatic Fallback** — Configure a backup engine (default: *Local LLM → Apple Translation*) so subtitles never stall if a server is offline or times out.
- **Built-in GitHub Auto-Updater** — Automatically checks `Kiritoodomoru/MandarinLive` for new versions on launch (or via **MandarinLive → Check for Updates…**) with one-click download, install, and relaunch.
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
1. Download `MandarinLive-1.1.0.dmg` (or build it with `./build_dmg.sh`).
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
