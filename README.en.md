<div align="center">

<img src="docs/assets/app-icon.png" width="96" height="96" alt="ClipKit Paste App Icon" />

# ClipKit Paste

**Native macOS 27 Liquid Glass Clipboard Manager, Permanent Snippets & Dynamic Island Paste Relay**

Built 100% with Apple system frameworks (`Swift 6.4` + `SwiftUI` + minimal `AppKit`) and **zero third-party dependencies**.

[![Platform](https://img.shields.io/badge/macOS-27.0%2B%20(Apple%20Silicon)-000000?logo=apple&logoColor=white)](https://github.com/aibinzhang712/ClipKit-Paste-open/releases)
[![Swift](https://img.shields.io/badge/Swift-6.4-F05138?logo=swift&logoColor=white)](Package.swift)
[![Dependencies](https://img.shields.io/badge/Dependencies-Zero-34C759)](Package.swift)
[![Release](https://img.shields.io/badge/Release-v1.17.6-2ea44f)](https://github.com/aibinzhang712/ClipKit-Paste-open/releases/latest)
[![License](https://img.shields.io/badge/License-Apache--2.0-blue.svg)](LICENSE)

[简体中文](README.md) · **English**

<br />

<img src="docs/screenshots/panel-dark.png" width="270" alt="ClipKit Paste Dark Panel Preview" />
&nbsp;&nbsp;&nbsp;&nbsp;
<img src="docs/screenshots/panel-light.png" width="270" alt="ClipKit Paste Light Panel Preview" />

</div>

---

## Interface Previews

> All 15 screenshots below are rendered natively from isolated offline synthetic fixtures — 100% authentic macOS UI with zero real clipboard or personal data.

### Fuzzy Search, On-Device OCR Highlights, Batch Paste & Quick Slots

| Pinyin Initials Search (`fbq` → Text, Code & Image OCR) | On-Device Vision OCR 2-Line Yellow Highlight (`SHA-256`) |
| :---: | :---: |
| <img src="docs/screenshots/panel-search.png" width="280" alt="ClipKit Paste Pinyin Initials Search Preview" /> | <img src="docs/screenshots/panel-ocr-search.png" width="280" alt="ClipKit Paste Vision OCR Yellow Highlight Search Preview" /> |

| 60fps Drag-Sweep Batch Multi-Select & Atomic Paste | Right-`⌘ + 1~9` 3×3 Blind-Paste Quick Slot Dial |
| :---: | :---: |
| <img src="docs/screenshots/panel-batch.png" width="280" alt="ClipKit Paste Batch Multi-Select Preview" /> | <img src="docs/screenshots/panel-quick-slots.png" width="280" alt="ClipKit Paste Right-Command Quick Slot Dial Preview" /> |

### MacBook Notch Dynamic Island HUD (All 4 Interactive Modes)

<div align="center">
  <img src="docs/screenshots/notch-dynamic-island.png" width="760" alt="ClipKit Paste MacBook Notch Dynamic Island HUD: Copy wing notice, capture paused alert, multi-step paste relay drawer, and 3x3 quick slot dial" />
</div>

### Multi-Step Follow-Up Paste Relay Editor & Floating Pill (External Displays)

<div align="center">
  <img src="docs/screenshots/panel-relay-workflow.png" width="760" alt="ClipKit Paste Follow-Up Steps Editor and Floating Paste Relay Mini-Capsule & Expanded Card" />
</div>

### Native macOS 27 8-Pane Settings Hub

| Appearance · Live Liquid Glass Preview & 3 Placement Modes | Notifications · Notch Alerts, 9 Sounds & 4-Level Force Touch Haptics |
| :---: | :---: |
| <img src="docs/screenshots/settings-appearance.png" width="420" alt="ClipKit Paste Appearance and Liquid Glass Preview Settings" /> | <img src="docs/screenshots/settings-notifications.png" width="420" alt="ClipKit Paste Notch Notifications, Sounds, and Force Touch Haptics Settings" /> |

| General · Login Launch, Menu Bar Toggle, Hotkey & Relay Policies | Groups · Permanent Groups, Local File Copies & `.clipkitbackup` |
| :---: | :---: |
| <img src="docs/screenshots/settings-general.png" width="420" alt="ClipKit Paste General and Follow-Up Relay Settings" /> | <img src="docs/screenshots/settings-groups.png" width="420" alt="ClipKit Paste Permanent Groups and Backup Settings" /> |

| iCloud · Serverless iCloud Drive Sync & Attachment Caps | Privacy & Permissions · Permission Matrix & Ignored Apps |
| :---: | :---: |
| <img src="docs/screenshots/settings-icloud.png" width="420" alt="ClipKit Paste Serverless iCloud Drive Sync Settings" /> | <img src="docs/screenshots/settings-privacy.png" width="420" alt="ClipKit Paste Privacy and System Permissions Settings" /> |

<div align="center">
  <img src="docs/screenshots/settings-about.png" width="540" alt="ClipKit Paste About Pane with Original macOS 27 Liquid Glass Icon" />
</div>

---

## Key Features

- **Pure Native macOS 27 Liquid Glass UI**: Continuous `NSGlassEffectView` panel with adjustable glass transparency (`0%–100%`), automatic Light/Dark & system accent adaptation, Reduce Transparency / Reduce Motion support, three panel positioning modes (near pointer / near text caret / remembered screen position), and an optional menu bar icon (hidden by default for a minimal menu bar).
- **Title-First Pinyin, Initials & Polyphone Fuzzy Search**: Character-level CJK/ASCII/digit tokenization delivers sub-10ms search across Chinese Pinyin initials (`jtid` → `集团ID`, `qf1903` → `清风1903`), full Pinyin, polyphones (`tbd`/`dbd` → `调拨单`), and multi-term queries. Inline custom title editing (`⌘E`) ranks highest, paired with inline type, time-range, and source-app filters.
- **Permanent Groups, Embedded Touch ID Guard & Serverless iCloud Drive Sync**:
  - Temporary clipboard history auto-purges by hours/days (`1–365` days) or max item count, while items saved in Permanent Groups or pinned are **permanently immune to auto-purge**.
  - Deleting permanent groups or removing items inside them prompts embedded **Touch ID** authentication (with automatic Apple Watch / Mac login password fallback).
  - Atomic JSON/asset-package sync over **iCloud Drive** (`NSFileCoordinator`, no paid Apple Developer certificate required) defaults to **permanent groups only**. Also supports `.clipkitbackup` local export and idempotent restore.
- **Multimodal Capture, Full Native Quick Look & Pin-to-Screen (`⌘P`)**:
  - Captures plain text, rich text/HTML, images, files/multi-file selections/folders (with one-click ZIP-and-copy), URLs, and hex/RGB colors, backed by local `SQLite3` (WAL) + SHA-256 content-addressed asset deduplication.
  - Press **`Space` / `⌘Y`** for full native Quick Look (trackpad pinch-to-zoom, Live Text copy, Markup, live `↑`/`↓` switching over APFS copy-on-write temp clones) or **`⌘O`** to hand off directly to Preview.app.
  - Press **`⌘P`** to float any image above all windows with two-finger pinch zoom, scroll/`⌘+scroll` zoom (with 100% haptic detent), 16pt outer screen-edge ear docking with hover peek, and `⌥+drag` file export.
- **60fps Drag-Sweep Multi-Select, Follow-Up Paste Relay & MacBook Notch Dynamic Island**:
  - **Batch Multi-Select & Atomic Paste**: Drag vertically across rows with 60fps edge auto-scroll, `⌘`-click, `⇧`-range, or `⌘A`. Switch between selection order and visual order with customizable delimiters for single-shot atomic paste, or press **`⌘⇧↩`** for queued sequential pasting.
  - **Multi-Step Follow-Up Paste Relay**: Attach ordered follow-up steps to any snippet (e.g., Username → Password → Verification Code). Each real `⌘V` advances automatically (compatible with Secure Input password fields); sensitive steps are masked and automatically wiped from the clipboard on completion or idle timeout.
  - **Dynamic Island Notch HUD**: Integrates non-activating two-wing copy/paste/error alerts, active Paste Relay controls, offline Translation drawer, Pause Capture indicator, and the Right-`⌘` Quick Slot dial seamlessly into MacBook camera notches.
- **Right-`⌘ + 1~9` Blind-Paste Quick Slots**: Hold Right `⌘` in the panel to open the 3×3 slot dial and bind snippets; press **Right `⌘ + 1~9`** anywhere while the panel is closed to blind-paste immediately (Left `⌘ + 1~9` is never intercepted).
- **On-Device Vision OCR, Offline Translation, Markdown Paste & Force Touch Haptics**:
  - On-device Apple `Vision` OCR with 2-line native yellow search-hit snippets and on-demand image text extraction.
  - Press **`⌘T`** for inline on-device translation powered by Apple's `Translation` framework (zero cloud uploads).
  - Built-in HTML / Rich Text to Markdown pasting and quick text transforms (trim empty lines, JSON pretty-print, join lines, extract numbers, split lines into items).
  - Includes 9 curated MIT / CC0 copy sounds and a hardware **Force Touch Taptic Engine** actuator controller with 4 strength presets.

See [CHANGELOG.md](CHANGELOG.md) for the complete version history.

---

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| **`⌘` + `` ` ``** *(customizable)* | Toggle main panel near pointer / caret / saved position |
| `↑` / `↓` | Move selection (live-updates Quick Look when open) |
| `↩` / `⇧↩` / `⌥↩` | Paste formatted / Paste plain text / Copy to clipboard only |
| `⌘1` – `⌘9` | Quick paste top 9 visible items |
| **Right `⌘` + `1`–`9`** | Bind slot in panel (hold Right `⌘` for 3×3 dial) / Global blind-paste when closed |
| `Space` / `⌘Y` | Toggle native macOS Quick Look preview |
| `⌘O` | Open selected item in Preview.app / default application |
| `⌘P` | Pin selected image onto screen as a floating window |
| `⌘T` | Toggle inline on-device offline translation |
| `⌘E` / `⌥⌘E` | Edit custom title inline / Edit item text content |
| `⌘I` | Open item details inspector |
| `⌘S` / `⌘N` | Archive into Permanent Group / Create new snippet in current group |
| `⌘A` / `⌘⇧↩` | Select all visible items / Start sequential paste queue |
| `⌫` / `⌘⌫` / `⌘Z` | Delete selected item(s) (Touch ID for permanent groups) / Undo delete |
| `⌘,` / `Esc` | Open Settings / Dismiss preview, clear search, or close panel |

---

## Installation

### Option 1: Prebuilt Binary (Recommended)

Download the latest release from [GitHub Releases](https://github.com/aibinzhang712/ClipKit-Paste-open/releases/latest) (Apple Silicon / `macOS 27.0+`):

- `ClipKit-Paste-1.17.6.dmg` *(recommended — drag into `Applications`)*
- `ClipKit-Paste-1.17.6-arm64.zip`
- `SHA256SUMS.txt` *(verify via `shasum -a 256 -c SHA256SUMS.txt`)*

> **macOS Gatekeeper (Ad-hoc Signing) Notice**
>
> This open-source release is ad-hoc signed without a paid Apple Developer ID notarization certificate. On first launch after downloading, if macOS displays "cannot be verified" or "is damaged", clear the quarantine attribute in Terminal:
> ```bash
> xattr -cr "/Applications/ClipKit Paste.app"
> ```
> Or allow it in **System Settings → Privacy & Security → Open Anyway**. You may also build directly from source below.

> **First Launch Tip**: The menu bar icon is hidden by default (toggleable anytime in Settings → General). Press **`⌘` + `` ` ``** after launch to summon ClipKit Paste.

### Option 2: Build from Source

**Requirements**: `macOS 27.0+` (Apple Silicon), `Xcode 27.2+` (`Swift 6.4+`)

```bash
git clone https://github.com/aibinzhang712/ClipKit-Paste-open.git
cd ClipKit-Paste-open

# 1. Run unit tests
xcrun swift test

# 2. Build Release binary & assemble .app bundle (dist/.artifacts/ClipKit Paste.app)
./scripts/build_app.sh

# 3. (Optional) Package Retina DMG installer (dist/ClipKit-Paste-<version>.dmg)
./scripts/build_dmg.sh

# 4. Launch app
open "dist/.artifacts/ClipKit Paste.app"
```

---

## Privacy & Permissions

ClipKit Paste is designed strictly as a **local-first, zero-telemetry** utility:

- All clipboard history stays locally in `~/Library/Application Support/ClipKitPaste/clipkit.sqlite` and the deduplicated `Assets/` store — nothing is sent to developer or third-party servers.
- Automatically honors `nspasteboard.org` privacy types (`ConcealedType`, `TransientType`, `AutoGeneratedType`), ignored-app rules, and one-click capture pause.
- See [SECURITY.md](SECURITY.md) for the full privacy architecture, macOS permission matrix, and vulnerability reporting process.

---

## Project Structure

```text
ClipKit-Paste-open/
├── Package.swift                 # Swift 6 manifest (zero external packages, system libsqlite3 only)
├── Sources/
│   ├── ClipKitPaste/             # App entry point (@main)
│   └── ClipKitCore/
│       ├── AppKitBridge/         # NSPanel, Liquid Glass, Notch HUD, Pin-to-Screen, Quick Look, Hotkey & Quick Slots
│       ├── Models/               # ClipItem, ClipGroup, Follow-Up Relay & iCloud sync models
│       ├── Search/               # Character-level Pinyin/polyphone fuzzy search & filter engine
│       ├── Services/             # Monitor, Atomic Batch Paste, Relay, Vision OCR, iCloud Sync, Touch ID, Haptics & Audio
│       ├── Storage/              # System SQLite3 (WAL) & SHA-256 content-addressed asset store
│       ├── ViewModels/           # @Observable state coordinator
│       └── Views/                # Main Panel, Cards, Notch HUD, Translation, Relay Editor & 8-pane Settings
├── Tests/ClipKitCoreTests/       # Unit & regression test suite
├── Resources/                    # App icon, multi-file icon & 9 curated MIT/CC0 copy sounds
├── scripts/                      # .app & Retina DMG build scripts
└── docs/PRD.md                   # Product requirements & native architecture specification (ZH)
```

---

## License & Acknowledgments

- Released under the **[Apache License 2.0](LICENSE)**. See [NOTICE](NOTICE) and [Resources/Sounds/ATTRIBUTION.md](Resources/Sounds/ATTRIBUTION.md) for third-party attributions.
- Contributions, bug reports, and feature ideas are welcome! Please read [CONTRIBUTING.md](CONTRIBUTING.md) before opening a Pull Request.
