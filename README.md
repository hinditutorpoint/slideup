<div align="center">

  <img src="promo_banner.jpg" alt="SlideUp Media Player Banner" width="100%" />

  # SlideUp

  **All-in-One Android Media Player, Video Editor & Utility Suite**

  [![Latest Release](https://img.shields.io/github/v/release/hinditutorpoint/slideup?style=flat-square&label=release&color=6C63FF)](https://github.com/hinditutorpoint/slideup/releases/latest)
  [![Downloads](https://img.shields.io/github/downloads/hinditutorpoint/slideup/total?style=flat-square&label=downloads&color=3DDC84)](https://github.com/hinditutorpoint/slideup/releases)
  [![Flutter](https://img.shields.io/badge/Flutter-3.29%2B-02569B?style=flat-square&logo=flutter&logoColor=white)](https://flutter.dev)
  [![Android](https://img.shields.io/badge/Android-8.0%2B%20(API%2026%2B)-3DDC84?style=flat-square&logo=android&logoColor=white)](https://developer.android.com)
  [![License](https://img.shields.io/badge/License-Source--Available-E05D44?style=flat-square)](LICENSE)

  <p>
    <a href="#download">Download</a> ·
    <a href="#screenshots">Screenshots</a> ·
    <a href="#features">Features</a> ·
    <a href="#tech-stack">Tech Stack</a> ·
    <a href="#contributing">Contributing</a> ·
    <a href="https://hinditutorpoint.github.io/slideup/">Website</a> ·
    <a href="https://github.com/bhsorg/slide-up">Desktop App</a>
  </p>

</div>

---

## Overview

**SlideUp** is a Flutter-based Android application that brings local media playback, multi-track video editing, batch FFmpeg conversion, IPTV playlist playback, document reading, and private file storage into one unified experience.

Looking for the desktop version? Check out **[SlideUp Desktop](https://github.com/bhsorg/slide-up)** or watch the **[Desktop Demo](https://youtu.be/giuWOOvzW4I)** and **[60FPS Promo Video](https://hinditutorpoint.github.io/slideup/intro_video.html)**.

---

## Download

Pre-built APKs are compiled automatically via [GitHub Actions](https://github.com/hinditutorpoint/slideup/actions/workflows/build_release.yml).

| Architecture | Compatibility | Download |
| :--- | :--- | :---: |
| **ARM64 (`arm64-v8a`)** *(Recommended)* | Modern 64-bit Android phones and tablets | [Download APK](https://github.com/hinditutorpoint/slideup/releases/latest/download/app-arm64-v8a-release.apk) |
| **ARMv7 (`armeabi-v7a`)** | Older 32-bit Android devices | [Download APK](https://github.com/hinditutorpoint/slideup/releases/latest/download/app-armeabi-v7a-release.apk) |
| **x86_64** | Emulators & Windows Subsystem for Android | [Download APK](https://github.com/hinditutorpoint/slideup/releases/latest/download/app-x86_64-release.apk) |

Full changelogs and previous builds are available on the **[Releases Page](https://github.com/hinditutorpoint/slideup/releases)**.

---

## Screenshots

<div align="center">

#### Video Player & Picture-in-Picture

| 4K Video Player | Floating PiP Window | Home & Recent Media |
| :---: | :---: | :---: |
| <img src="screenshots/video-player.png" alt="4K Video Player" width="240" /> | <img src="screenshots/pip-mod.png" alt="Picture-in-Picture Mode" width="240" /> | <img src="screenshots/recent-usage.png" alt="Home and Recent Media" width="240" /> |

#### Video Editor

| Timeline & Trimming | Filters & Tools | Image Overlays |
| :---: | :---: | :---: |
| <img src="screenshots/video-editor-screen.png" alt="Video Editor Timeline" width="240" /> | <img src="screenshots/video-editor-more-tools.png" alt="Video Editor Filters and Tools" width="240" /> | <img src="screenshots/video-editor-images.png" alt="Video Editor Image Overlays" width="240" /> |

#### Audio Player & IPTV

| Audio Player & Equalizer | IPTV Stream Player | Playlists & Categories |
| :---: | :---: | :---: |
| <img src="screenshots/audio-player.png" alt="Audio Player" width="240" /> | <img src="screenshots/iptv-player.png" alt="IPTV Stream Player" width="240" /> | <img src="screenshots/iptv-playlist.png" alt="IPTV Playlists" width="240" /> |

#### Reader, Converter & Browser

| PDF & EPUB Reader | Batch Media Converter | Private Browser |
| :---: | :---: | :---: |
| <img src="screenshots/docs.png" alt="Document Reader" width="240" /> | <img src="screenshots/media-convertor.png" alt="Batch Media Converter" width="240" /> | <img src="screenshots/private-browser.png" alt="Private Browser" width="240" /> |

</div>

---

## Features

### Video Player
- Powered by `media_kit` (`libmpv`) with support for MP4, MKV, AVI, FLV, WebM, TS, and MOV.
- Dual touch gestures for brightness, volume, and precision scrubbing.
- Floating Picture-in-Picture (PiP) mode via `simple_pip_mode`.
- Multi-audio track switching, external subtitles, `0.25x – 4.0x` playback speed, and equalizer controls.
- Frame capture (`PNG`, `JPG`, `BMP`) and audio extraction (`MP3`, `FLAC`).

### Video & Reel Editor *(Beta)*

> **Note:** The Video & Reel Editor suite is under active testing and stabilization. Core editing tools are functional; transitions and background export optimizations are in progress.

| Module | Summary | Status |
| :--- | :--- | :---: |
| **Magnetic Multi-Track Timeline** | Layered video, audio, text, image, sticker, and shape tracks with trim, split, reorder, zoom (`0.5x – 3.0x`), and undo/redo | Beta |
| **Interactive Canvas** | Drag, pinch-resize, rotate, snap guides, z-index ordering, and social presets (`9:16`, `1:1`, `4:5`, `16:9`, `4:3`, `3:4`, custom) | Beta |
| **Multi-Track Audio Mixer** | Simultaneous primary and background audio tracks with per-track volume, ducking, fade envelopes, and drift compensation | Beta |
| **Keyframing & Speed Ramping** | Variable speed curves (`0.1x – 8.0x`) with linear/bezier interpolation and pitch preservation | Beta |
| **Typography & Styling** | Multi-font text overlays with gradients, strokes, shadows, background badges, and entry/exit animations | Functional |
| **Color Grading & Filters** | Brightness, contrast, saturation, temperature, tint, exposure, vignette, hue, and cinematic LUT presets | Functional |
| **Stock Assets (Pixabay)** | In-app search and preview for royalty-free stock music and videos with one-tap timeline insertion | Beta |
| **AI Image Generator** | Text-to-image studio with negative prompts, style presets, and aspect ratio matching | Beta |
| **Filmstrip & File Picker** | Cached asynchronous timeline thumbnails and persistent last-used directory picker | Optimizing |
| **Transitions Engine** | FFmpeg `xfade` transitions (dissolve, wipe, slide, circle, zoom) between cuts | In Development |
| **Background Export Pipeline** | Foreground-service rendering (`720p`, `1080p`, `2K`, `4K` at `24/30/60 FPS`) with MediaCodec acceleration and temp cleanup | In Development |

### Audio Player
- Background and lock-screen media controls powered by `just_audio` and `audio_service`.
- 10-band equalizer with genre presets and volume booster.

### Batch Media Converter
- Audio-to-Audio, Video-to-Video, and Video-to-Audio conversion (`MP3`, `AAC`, `FLAC`, `WAV`, `Opus`, `MP4`, `MKV`, `WebM`).
- Hardware-accelerated encoding via MediaCodec when available.
- Foreground service execution with persistent progress notifications.

### IPTV Playlist Player *(Bring Your Own Playlist)*
- Supports user-provided M3U URLs, local `.m3u` files, and Xtream Codes API.
- Split-screen layout for simultaneous playback and channel browsing.
- *SlideUp does not host, bundle, or provide any IPTV channels or copyrighted streams.*

### Document & E-Book Reader
- **PDF:** Continuous scrolling, text search, page jumping, and bookmarks via `syncfusion_flutter_pdfviewer`.
- **EPUB:** Chapter navigation, font scaling, night mode, and reading progress tracking.
- **TXT:** Clean, distraction-free text viewer.

### Biometric Vault & Private Browser
- **Private Vault:** Sandboxed local file storage protected by fingerprint, face unlock, or PIN (`local_auth`).
- **Private Browser:** Incognito browsing with built-in tracker/ad blocking and direct media downloading.

---

## Tech Stack

| Layer | Technologies |
| :--- | :--- |
| **Framework** | Flutter 3.29+ · Dart 3.8+ |
| **State Management** | Riverpod (`flutter_riverpod`) |
| **Video Playback** | MediaKit (`media_kit`, `media_kit_video`, `libmpv`) |
| **Media Processing** | FFmpeg Kit (`ffmpeg_kit_flutter_new`) |
| **Audio** | JustAudio & AudioService (`just_audio`, `audio_service`) |
| **Documents** | Syncfusion PDF Viewer (`syncfusion_flutter_pdfviewer`) |
| **Storage & Database** | SQLite (`sqflite`), Hive (`hive_flutter`), `flutter_secure_storage` |
| **Security & Auth** | `local_auth`, `crypto`, `cryptography` |

---

## Repository Stats

| Platform | Repository | Downloads | Stars | Issues | Last Commit |
| :--- | :--- | :---: | :---: | :---: | :---: |
| **Android** | [hinditutorpoint/slideup](https://github.com/hinditutorpoint/slideup) | ![Downloads](https://img.shields.io/github/downloads/hinditutorpoint/slideup/total?style=flat-square&label=&color=3DDC84) | ![Stars](https://img.shields.io/github/stars/hinditutorpoint/slideup?style=flat-square&label=&color=E3B341) | ![Issues](https://img.shields.io/github/issues/hinditutorpoint/slideup?style=flat-square&label=) | ![Last Commit](https://img.shields.io/github/last-commit/hinditutorpoint/slideup?style=flat-square&label=) |
| **Desktop** | [bhsorg/slide-up](https://github.com/bhsorg/slide-up) | ![Downloads](https://img.shields.io/github/downloads/bhsorg/slide-up/total?style=flat-square&label=&color=6C63FF) | ![Stars](https://img.shields.io/github/stars/bhsorg/slide-up?style=flat-square&label=&color=E3B341) | ![Issues](https://img.shields.io/github/issues/bhsorg/slide-up?style=flat-square&label=) | ![Last Commit](https://img.shields.io/github/last-commit/bhsorg/slide-up?style=flat-square&label=) |

---

## Contributing

Contributions, bug reports, and feature suggestions are welcome.

1. Fork the repository and create a branch from `main`:
   ```bash
   git checkout -b feat/your-feature-name
   ```
2. Follow the [Setup Guide](SETUP_GUIDE.md) to configure your local environment.
3. Run static analysis and tests before opening a pull request:
   ```bash
   flutter analyze
   flutter test
   ```
4. Submit a pull request with a clear summary of your changes.

See [CONTRIBUTING.md](CONTRIBUTING.md) for coding standards and contribution guidelines.

---

## Support

If SlideUp is useful to you, consider supporting ongoing development:

- **Sponsor:** [GitHub Sponsors](https://github.com/sponsors/hinditutorpoint)
- **Star:** [Android Repository](https://github.com/hinditutorpoint/slideup/stargazers) · [Desktop Repository](https://github.com/bhsorg/slide-up/stargazers)
- **Feedback:** Report bugs or request features via [GitHub Issues](https://github.com/hinditutorpoint/slideup/issues)

---

## License

Copyright (c) 2026 SlideUp Project (hinditutorpoint). All rights reserved.

This project is released under a **Restricted Source-Available License**. You may inspect, evaluate, and learn from the source code for personal and educational purposes, but you may **not** clone, re-brand, distribute, or publish this software on any app store without written authorization. See [LICENSE](LICENSE) for full terms.
