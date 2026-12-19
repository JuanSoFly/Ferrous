<p align="center">
  <img src="assets/ic_launcher.png" width="120" height="120" alt="Ferrous Reader Logo" />
</p>

<h1 align="center">Ferrous Reader</h1>

<p align="center">
  <strong>A fast, offline book and document reader for Android, built with Flutter and Rust.</strong>
</p>

<p align="center">
  <a href="https://github.com/JuanSoFly/Ferrous/releases/latest"><img src="https://img.shields.io/github/v/release/JuanSoFly/Ferrous?style=flat-square&color=8C1D18" alt="Latest Release" /></a>
  <img src="https://img.shields.io/badge/Platform-Android%207.0%2B%20(API%2024%2B)-3DDC84?style=flat-square&logo=android&logoColor=white" alt="Platform" />
  <img src="https://img.shields.io/badge/Flutter-3.44%2B-02569B?style=flat-square&logo=flutter&logoColor=white" alt="Flutter" />
  <img src="https://img.shields.io/badge/Rust-1.80%2B-DEA584?style=flat-square&logo=rust&logoColor=black" alt="Rust" />
  <img src="https://img.shields.io/badge/Architecture-Flutter_Rust_Bridge_v2-black?style=flat-square" alt="FRB v2" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue?style=flat-square" alt="License: MIT" /></a>
</p>

<p align="center">
  <a href="https://github.com/JuanSoFly/Ferrous/releases/latest">
    <img src="https://img.shields.io/badge/Download_APK-Latest_Release-8C1D18?style=for-the-badge&logo=android&logoColor=white" alt="Download Latest Release" height="38" />
  </a>
  <a href="https://apps.obtainium.imranr.dev/redirect?r=obtainium://add/https://github.com/JuanSoFly/Ferrous">
    <img src="https://img.shields.io/badge/Obtainium-Install-blue?style=for-the-badge&logo=android&logoColor=white" alt="Get it on Obtainium" height="38" />
  </a>
</p>

<p align="center">
  <img src="assets/ferrous-sequence.gif" alt="Ferrous Reader Showcase" width="100%" />
</p>

<p align="center">
  <a href="#download">Download</a> •
  <a href="#overview">Overview</a> •
  <a href="#app-walkthrough">App Walkthrough</a> •
  <a href="#key-features">Key Features</a> •
  <a href="#spatial-dimensions">Spatial Dimensions</a> •
  <a href="#supported-formats">Supported Formats</a> •
  <a href="#architecture">Architecture</a> •
  <a href="#technical-specifications">Technical Specifications</a> •
  <a href="#prerequisites">Prerequisites</a> •
  <a href="#getting-started">Getting Started</a> •
  <a href="#building-releases">Building Releases</a> •
  <a href="#project-structure">Project Structure</a> •
  <a href="#troubleshooting">Troubleshooting</a>
</p>

---

## Download

<p>
  <a href="https://github.com/JuanSoFly/Ferrous/releases">
    <img src="https://img.shields.io/github/downloads/JuanSoFly/Ferrous/total?style=flat-square&color=8C1D18" alt="Total Downloads" />
  </a>
</p>

Download precompiled Android APKs from [GitHub Releases](https://github.com/JuanSoFly/Ferrous/releases/latest), or install with automatic updates via [Obtainium](https://apps.obtainium.imranr.dev/redirect?r=obtainium://add/https://github.com/JuanSoFly/Ferrous):

| Architecture | Target Devices | Release Asset Pattern | Download |
| :--- | :--- | :--- | :--- |
| **`arm64-v8a`** | Modern 64-bit phones & tablets *(Recommended)* | `ferrous-v*-arm64-v8a.apk` | [**Latest arm64-v8a APK**](https://github.com/JuanSoFly/Ferrous/releases/latest) |
| **`armeabi-v7a`** | Legacy 32-bit Android devices | `ferrous-v*-armeabi-v7a.apk` | [**Latest armeabi-v7a APK**](https://github.com/JuanSoFly/Ferrous/releases/latest) |
| **`x86_64`** | Android emulators & ChromeOS | `ferrous-v*-x86_64.apk` | [**Latest x86_64 APK**](https://github.com/JuanSoFly/Ferrous/releases/latest) |

> [!TIP]
> Not sure which build to pick? Choose **`arm64-v8a`**—it works on almost all modern Android phones.

> [!NOTE]
> **Verify downloads:** Every release includes `SHA256SUMS.txt` and `.sha256` checksum files:
> ```bash
> sha256sum -c SHA256SUMS.txt
>
> # Or verify build provenance via GitHub CLI
> gh attestation verify ferrous-v1.4.8-arm64-v8a.apk --repo JuanSoFly/Ferrous
> ```
> *(F-Droid metadata is tracked in [`fdroid/com.juansofly.ferrous.yml`](fdroid/com.juansofly.ferrous.yml)).*

---

## Overview

Ferrous Reader is an open-source, offline-first reader for Android built for speed and clean typography. It pairs a **Flutter** UI with a **Rust** engine via `flutter_rust_bridge`, running heavy work—PDF rendering, storage scanning, archive extraction, and text processing—on background native threads for smooth 120Hz reading.

> [!NOTE]
> Ferrous is 100% offline with zero telemetry or analytics. Your library, progress, themes, and notes stay locally on your device.

---

## App Walkthrough

<table>
  <thead>
    <tr>
      <th width="25%" align="center">Library</th>
      <th width="25%" align="center">Filter &amp; Sort</th>
      <th width="25%" align="center">Collections</th>
      <th width="25%" align="center">Reading</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td width="25%" align="center" valign="top"><img src="assets/screenshots/library.png" width="195" alt="Library" /></td>
      <td width="25%" align="center" valign="top"><img src="assets/screenshots/organize-settings.png" width="195" alt="Filter and Sort" /></td>
      <td width="25%" align="center" valign="top"><img src="assets/screenshots/collections.png" width="195" alt="Collections" /></td>
      <td width="25%" align="center" valign="top"><img src="assets/screenshots/reading.png" width="195" alt="Reading" /></td>
    </tr>
    <tr>
      <td width="25%" align="center" valign="top">Multi-theme shelves for books &amp; comics with progress badges.</td>
      <td width="25%" align="center" valign="top">Filter by 9 formats or unread, sort, and switch grid or list views.</td>
      <td width="25%" align="center" valign="top">Group books into custom shelves with counts and quick access.</td>
      <td width="25%" align="center" valign="top">3D page turns, chapter drawer, and paged or scroll modes.</td>
    </tr>
    <tr>
      <th width="25%" align="center">Typography</th>
      <th width="25%" align="center">Themes &amp; Paper</th>
      <th width="25%" align="center">Annotations</th>
      <th width="25%" align="center">Text-to-Speech</th>
    </tr>
    <tr>
      <td width="25%" align="center" valign="top"><img src="assets/screenshots/book-tweaks.png" width="195" alt="Typography" /></td>
      <td width="25%" align="center" valign="top"><img src="assets/screenshots/themes.png" width="195" alt="Themes and Paper" /></td>
      <td width="25%" align="center" valign="top"><img src="assets/screenshots/annotation.png" width="195" alt="Annotations" /></td>
      <td width="25%" align="center" valign="top"><img src="assets/screenshots/text-to-speech.png" width="195" alt="Text-to-Speech" /></td>
    </tr>
    <tr>
      <td width="25%" align="center" valign="top">Tune fonts, weight, spacing, alignment, margins &amp; hyphenation.</td>
      <td width="25%" align="center" valign="top">8 color palettes paired with 9 realistic paper textures.</td>
      <td width="25%" align="center" valign="top">5-color or E-Ink highlights &amp; notes grouped by book.</td>
      <td width="25%" align="center" valign="top">Tap any word to listen with speed, styles &amp; auto-advance.</td>
    </tr>
  </tbody>
</table>

---

## Key Features

- **Floating Reading Bubbles**: Keep up to 5 books floating as compact cover heads over any app. Tap a bubble to read in a floating card, switch books from the top head strip, launch from the library, readers, or Split View, auto-minimize on Home, or drag down to `X` to close. *(Opt-in via **Settings > Floating Reading Bubbles**; off by default.)*
- **Screen-Fitted Paging**: Fits EPUB, MOBI/AZW, and TXT chapters cleanly to your screen in horizontal or vertical paged modes, plus continuous scroll.
- **Typography & Paper Themes**: Customizable fonts, spacing, and margins with 8 color palettes, 9 realistic paper textures, and subtle book spine shading.
- **3D Page Turn**: Smooth page-curl animations alongside slide and instant page transitions.
- **Split View**: Read two books or documents side by side with an adjustable divider and quick swap.
- **E-Ink Mode**: High-contrast monochrome reading theme with instant page turns.
- **Fast PDF Engine**: Powered by Google PDFium for crisp rendering, quick page flipping, text selection, and automatic margin cropping.
- **Comic & Manga Reader**: Direct CBZ, CBR, ZIP, and RAR support with smooth zooming and adaptive edge colors.
- **Text-to-Speech (TTS)**: Sentence-synced narration with customizable highlight styles, speed, pitch, and background playback across floating bubbles with notification controls.
- **Instant Dictionary**: Look up word definitions directly from the text selection menu.
- **Fast Local Scanning**: Indexes books across device folders and Android storage trees in seconds.
- **Private & Offline**: Zero telemetry, zero analytics, local Hive storage, and built-in diagnostic log export.

---

## Spatial Dimensions

Switch between 5 built-in interface layouts that adapt navigation and library presentation:

| Dimension | Navigation | Library View | Style |
| :--- | :--- | :--- | :--- |
| **Modernist** | Bottom Glass Bar | Masonry Grid | Soft rounded cards with familiar bottom navigation. |
| **Floating Island** | Floating Pill Dock | Bento Cards | Detached translucent dock with magazine-style cards. |
| **Cyber Terminal** | Top Command Bar | Compact Data View | Crisp geometric layout with monospace accents. |
| **Athenaeum** | Top Ribbon | Book Spine Catalog | Classic library catalog feel with index markers. |
| **Compact Slate** | Micro Dock | Dense List | Flat, minimal list built for quick browsing. |

---

## Supported Formats

| Format | Parser | Renderer | TTS | Highlights |
| :--- | :--- | :--- | :---: | :--- |
| **PDF** (`.pdf`) | Rust (`pdfium-render`) | Native bitmaps | Yes | Fast page flipping, text selection, continuous scroll, auto margin trim |
| **EPUB** (`.epub`) | Dart (`epubx`) + Rust covers | Native Flutter widgets | Yes | Paged & scroll reading, custom typography, hyphenation, CSS themes |
| **MOBI / AZW / AZW3** (`.mobi`, `.azw`, `.azw3`) | Rust PalmDOC/PDB | Native Flutter widgets | Yes | Chapters, embedded images, metadata, paged & scroll modes |
| **Comics & Manga** (`.cbz`, `.cbr`, `.zip`, `.rar`) | Rust (`zip`, `unrar-rs`, `jpeg-decoder`) | Canvas image stream | No | Streaming archive loading, direct JPEG decoding, pinch-to-zoom |
| **Plain Text** (`.txt`) | Rust (`chardetng`, `encoding_rs`) | Native layout widgets | Yes | Automatic encoding detection, clean paragraph formatting |
| **Word** (`.docx`) | Rust (`docx-rs`) | Native layout widgets | Yes | Paragraph styling and formatted tables |

---

## Architecture

Flutter handles UI, layout, and gestures, while Rust runs compute-heavy file and rendering tasks on background threads.

```mermaid
flowchart LR
    UI["Flutter Frontend<br/>(UI Isolate)"]
    FFI["flutter_rust_bridge v2<br/>(FFI)"]
    RUST["Rust Engine<br/>(tokio)"]

    PDF["PDFium<br/>(PDF Rendering)"]
    SCAN["walkdir<br/>(Storage Scanner)"]
    PARSERS["Format Decoders<br/>(MOBI, CBZ, CBR, DOCX, TXT)"]
    TTS["TTS Pipeline<br/>(Text Segmentation)"]

    UI <===>|"Type-Safe FFI"| FFI
    FFI <===>|"Async Workers"| RUST

    RUST --> PDF
    RUST --> SCAN
    RUST --> PARSERS
    RUST --> TTS
```

### Separation of Concerns

- **Flutter (Frontend)**: Material 3 UI, 5 layout dimensions, paged and continuous readers, expanded floating bubble canvas, local Hive storage, annotations, and dictionary lookup.
- **Android Native (Kotlin)**: Scoped storage (SAF) bridge and the opt-in floating bubble head overlay service with foreground notification controls.
- **Rust (Backend)**: Async I/O with `tokio`, PDFium rendering and caching, streaming ZIP/RAR and JPEG decoding, TTS sentence segmentation, and text encoding detection.

---

## Technical Specifications

| Component | Technology | Details |
| :--- | :--- | :--- |
| **Target OS** | Android 7.0+ (API 24+) | Compile SDK 36; `arm64-v8a`, `armeabi-v7a`, `x86_64` |
| **Frontend** | Flutter 3.44+ (Dart ^3.5.4) | Material 3 UI, custom readers, gesture handling |
| **Backend** | Rust 1.80+ (2021 Edition) | Native file parsing, indexing, and rendering |
| **FFI** | `flutter_rust_bridge` 2.11.1 | Type-safe Dart–Rust bindings |
| **PDF Engine** | Google PDFium (`pdfium-render` 0.8.37) | Dynamic native library (`libpdfium.so`) |
| **Archives** | `zip` 2.2, `unrar-rs` 0.15.0, `jpeg-decoder` 0.3 | Streaming extraction and direct JPEG decoding |
| **Text** | `chardetng`, `encoding_rs`, `hyphenatorx` | Encoding detection and multilingual hyphenation |
| **Build Profile** | Fat LTO, stripped symbols, `panic = "abort"` | Smaller release APK footprint |
| **Storage** | Hive (`hive_flutter` 1.1.0) | Local embedded key-value store |
| **Concurrency** | `tokio` | Multi-threaded background workers |
| **File Access** | Android SAF + Rust `walkdir` | Scoped storage support with fast directory scans |

---

## Prerequisites

Before building Ferrous, ensure the following tools are installed on your host system:

- **Flutter SDK**: `3.44.0` or higher ([Installation Guide](https://docs.flutter.dev/get-started/install))
- **Rust Toolchain**: `1.80.0` or higher (`stable`)
  ```bash
  rustup default stable
  ```
- **Android Targets for Rust**:
  ```bash
  rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
  ```
- **Android NDK**: Version `r26d` or `r26b` (configured via `ANDROID_NDK_HOME`)
- **JDK**: Java Development Kit 17 (Temurin recommended)
- **flutter_rust_bridge_codegen**:
  ```bash
  cargo install flutter_rust_bridge_codegen --version 2.11.1
  ```

---

## Getting Started

Follow these steps to set up the development environment, compile dependencies, and run Ferrous on an Android device or emulator:

### 1. Clone the Repository

```bash
git clone https://github.com/JuanSoFly/Ferrous.git
cd Ferrous
```

### 2. Configure Environment (Optional)

If you use local tool paths, you can source the environment helper:

```bash
source ./setup_env.sh
```

### 3. Fetch Flutter Dependencies

```bash
flutter pub get
```

### 4. Generate Bridge Bindings

Generate the type-safe FFI glue code between Dart and Rust:

```bash
flutter_rust_bridge_codegen generate
```

### 5. Install PDFium Binaries

Ferrous requires `libpdfium.so` for each targeted Android architecture. An automated helper script is provided to download and place prebuilt binaries:

```bash
# Default installs arm64-v8a and armeabi-v7a
bash scripts/setup-pdfium-android.sh
```

> [!TIP]
> If developing on an Android emulator, include `x86_64`:
> ```bash
> PDFIUM_ABIS="arm64-v8a,x86_64" bash scripts/setup-pdfium-android.sh
> ```
> For offline manual setup instructions, refer to [docs/pdfium-setup.md](docs/pdfium-setup.md).

### 6. Run the App

Connect an Android device with USB debugging enabled (or start an emulator) and execute:

```bash
flutter run
```

---

## Building Releases

To generate optimized Android production packages:

### Split APKs (Recommended)

Generating separate APKs per ABI significantly reduces download sizes. Production builds apply code obfuscation, symbol splitting, and icon tree-shaking:

```bash
flutter build apk --split-per-abi --release --obfuscate --split-debug-info=build/app/outputs/symbols --tree-shake-icons
```

Outputs are generated in `build/app/outputs/flutter-apk/`:
- `ferrous-v1.4.8-arm64-v8a.apk` (modern 64-bit devices)
- `ferrous-v1.4.8-armeabi-v7a.apk` (legacy 32-bit devices)
- `ferrous-v1.4.8-x86_64.apk` (emulators & ChromeOS)

### Android App Bundle (AAB)

For distribution through Google Play:

```bash
flutter build appbundle --release --obfuscate --split-debug-info=build/app/outputs/symbols
```

Output:
`build/app/outputs/bundle/release/app-release.aab`

---

## Project Structure

```text
Ferrous/
├── .github/workflows/       # CI/CD lint, release packaging & download stats
├── android/                 # Android native project, SAF & floating bubble overlay
│   └── app/src/main/jniLibs # Target ABI native libraries (libpdfium.so)
├── assets/                  # Launcher icons, showcase animations & visuals
├── docs/                    # Technical guides (PDFium setup, architecture notes)
├── fdroid/                  # F-Droid packaging metadata (com.juansofly.ferrous.yml)
├── lib/                     # Flutter presentation & logic layer (package:ferrous)
│   ├── app/                 # Application shell & bottom navigation
│   ├── core/                # SafeScreenPaginator, models, dimensions & services
│   ├── data/                # Hive adapters, repositories, SAF & TTS services
│   ├── features/            # Feature modules
│   │   ├── annotations/     # Notes & centralized Annotations Hub
│   │   ├── bubbles/         # Floating reading bubbles, head strip & quick picker
│   │   ├── collections/     # Custom shelves & book grouping
│   │   ├── dictionary/      # In-app word definitions dialog
│   │   ├── library/         # Library carousel, grid views & book cards
│   │   ├── reader/          # Format readers (PDF, EPUB, MOBI, CBZ, TXT, DOCX, Split)
│   │   └── settings/        # Themes, spatial dimensions, bubbles & library locations
│   └── src/rust/            # Auto-generated Dart FFI bridge code
├── rust/                    # Native Rust compute crate (crate:rust_lib_ferrous)
│   ├── Cargo.toml           # Crate dependencies & fat LTO release profile
│   └── src/api/             # Rust exposed API modules (PDF, PalmDOC, CBZ, TXT, DOCX, scan)
├── rust_builder/            # Cargokit integration layer for cross-compiling Rust
└── scripts/                 # Automation scripts (setup-pdfium-android.sh, stats graph)
```

---

## Troubleshooting

### Floating Reading Bubbles Permission (Android 13+ / Sideloaded APKs)

If **Display over other apps** is greyed out after installing via GitHub Releases or Obtainium:

1. Open **Settings > Floating Reading Bubbles** in Ferrous and tap **Open App Info** (or open Ferrous in Android App Info).
2. Tap the **⋮** menu in the top-right corner and select **Allow restricted settings**.
3. Return to **Settings > Floating Reading Bubbles** and enable **Display over other apps**.

> [!TIP]
> On Xiaomi/POCO, OPPO, and Vivo devices, also allow **Display pop-up windows while running in the background** and set battery optimization to **Unrestricted** so tapping a collapsed bubble opens smoothly.

### Missing PDFium Library (`dlopen failed`)

> [!IMPORTANT]
> If the app crashes on opening a PDF with `Failed to bind to pdfium library: dlopen failed: library "libpdfium.so" not found`, ensure that `scripts/setup-pdfium-android.sh` has been executed for your target device's ABI, and verify that `android/app/src/main/jniLibs/<abi>/libpdfium.so` exists before running `flutter run`.

### Out-of-Sync FFI Bindings

If you modify files under `rust/src/api/`, re-run the code generator to update the Dart bindings:

```bash
flutter_rust_bridge_codegen generate
```

### Diagnostic Logging & Issue Reporting

If you hit an unexpected error or file parsing issue:

1. Open **Settings > Diagnostic Logs** in the app to view the logs.
2. Tap **Feedback / Report Issue** to copy the diagnostic log to your clipboard.
3. Paste it into a [GitHub Issue](https://github.com/JuanSoFly/Ferrous/issues).

---

<p align="center">
  <a href="https://github.com/JuanSoFly/Ferrous/releases">
    <img src="assets/downloads-graph.svg" alt="Ferrous Reader Downloads" width="760" />
  </a>
</p>
