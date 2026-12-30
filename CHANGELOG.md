# Changelog

All notable changes to **ClipKit Paste** are documented in this file.

## [1.17.6] - 2026-12-30

- ClipKit checks Accessibility access at launch, offers a shortcut to System Settings when access is missing, and rechecks after you open settings.
- The picker checks access to the destination before closing. If access is missing, the selection stays visible and Option-Return still copies it. Quick slots and translated text now wait for paste submission before reporting success.

## [1.17.5] - 2026-12-30

- Fixed a Chrome issue where pressing Return in the picker could copy without pasting. ClipKit requests the browser's accessibility tree and retries missing focus information before the picker takes the keyboard. It also allows time for Chrome to confirm a restored field.

## [1.17.4] - 2026-12-30

- The picker now waits for Return or keypad Enter to be released before handing the keyboard back. Closing Quick Look during a paste no longer takes focus back to the picker.
- Panel pastes remember the original window and control. If focus moves, ClipKit tries to restore the original input in that window. When it cannot verify the destination, it keeps the selection on the clipboard for manual paste and leaves the first relay step pending.

## [1.17.3] - 2026-12-16

### Visual & Branding
- Replaced the application icon with a 100% original macOS 27 Liquid Glass layered-clipboard icon (`Resources/AppIcon.icns`, full 10-resolution `.iconset` masked with Apple's continuous superellipse squircle), updated across the app bundle, About pane, DMG volume icon, and README (`docs/assets/app-icon.png`).

## [1.17.2] - 2026-12-16

### Open-Source Release & Compliance
- First public open-source release under the **Apache License 2.0** (`LICENSE` + `NOTICE`).
- Removed proprietary third-party audio copying from `scripts/build_app.sh`; switched the default copy sound for fresh installations to the bundled MIT/CC0 `copy-minimal.wav`.
- Added bilingual `README.md` / `README.en.md`, `CHANGELOG.md`, `CONTRIBUTING.md`, `SECURITY.md`, and GitHub Issue / PR templates.
- Sanitized test fixtures, PRD documentation, and internal code comments to use strictly synthetic sample data.

## [1.17.1] - 2026-12-10

- **Optional Menu Bar Icon**: Added `showMenuBarIcon` preference (off by default for a clutter-free menu bar); the app remains accessible via global hotkey (`⌘~`) and the in-panel settings button, with instant toggle in Settings → General.

## [1.17.0] - 2026-12-10

- **Motion & Surface Depth Retune**: Introduced tiered `ClipMotion` curves (`quick` / `state` / `capsule` / `hero` / `leave`) with ease-out-expo panel reveal (96.5% scale + 10pt rise), row press-down settle (`0.988`), 60ms hover-intent filtering, rebuilt brightness ladders on Liquid Glass, system-accent light-mode selection, two-layer contact + ambient shadows, and viewport-edge row softening.

## [1.16.4] - 2026-12-07

- **Pin-to-Screen Trackpad Pinch Zoom**: Multi-layer trackpad two-finger pinch-to-zoom (`magnifyWithEvent`) and zoom HUD badge on floating pinned image windows (`⌘P`).

## [1.16.3] - 2026-12-07

- **Quick Slots & Permissions UX**: Clickable 3×3 slot binding directly from Settings/HUD, streamlined Accessibility & Input Monitoring request actions, and trackpad pinch zoom improvements.

## [1.16.2] - 2026-12-07

- **Hardware Force Touch Haptic Engine**: Added `HapticService` driving the physical MacBook trackpad Taptic Engine actuator (works even on keyboard shortcuts without finger pressure, with safe fallback to `NSHapticFeedbackManager`) and 4-level strength settings (`Light` / `Medium` / `Strong` / `Heavy`) with live preview.

## [1.16.1] - 2026-12-07

- **Unified Dynamic Island Notch HUD**: Unified Right-`⌘` Quick Slot 3×3 dial, offline Translation drawer, Follow-Up Paste Relay controls, and Pause Capture alerts into the native MacBook Notch Dynamic Island silhouette.

## [1.16.0] - 2026-12-07

- **Power User Suite**:
  - **On-Demand Vision OCR Extract**: Extract text from any image card and paste/copy directly.
  - **HTML / Rich Text to Markdown Paste**: Built-in `MarkdownConverter` for clean Markdown pasting.
  - **Inline Offline Translation (`⌘T`)**: Uses Apple's on-device `Translation` framework with zero cloud upload.
  - **Pin-to-Screen Floating Images (`⌘P`)**: Pure-pointer floating image windows with outer-edge 16pt ear docking, hover peek, zoom (with 100% haptic detent), `⌥+drag` file export, and multi-display support.
  - **Right-`⌘ + 1~9` Quick Slots**: Hold Right `⌘` in panel to open the 3×3 dial, bind slots, and blind-paste from anywhere without opening the panel (never intercepts Left `⌘ + 1~9`).
  - **Unified Paste Queue & Follow-Up Relay**, **Text Caret Anchor Positioning**, and **Taptic Feedback**.

## [1.15.0 – 1.15.7] - 2026-12-07

- **Multi-Step Follow-Up Paste Relay**: Attach follow-up paste steps (e.g., Username → Password → OTP/Code) to any snippet with sensitive step masking, native `⌘V` advancement (safe with Secure Input password fields), configurable idle countdown auto-clear, and automatic clipboard wipe on completion.
- **Notch Dynamic Island Integration**: Hosted active relay progress and one-click step actions inside the MacBook notch.
- **Inline Title Editing (`⌘E`)**: Edit and add card custom titles inline without a popup popover.

## [1.14.0 – 1.14.15] - 2026-12-06

- **2-Line OCR Context Snippets**: Highlighted OCR search hits with macOS native yellow find-highlight.
- **60fps Drag-Sweep Multi-Select**: Pixel-smooth `NSScrollView` edge auto-scroll, cross-screen range sweep selection, live numbering badges, and zero-reflow leading badge swap.
- **Folder & Multi-File Enhancements**: Finder-compatible multi-file pasteboard, stacked multi-file preview with inline ZIP-and-copy button, and folder TCC usage descriptions.
- **Refined Visuals & Polish**: Custom app icon & multi-file cabinet icon, borderless selection tint, natural notch paste feedback copy, and zero-jitter row clicks.

## [1.13.0 – 1.13.1] - 2026-12-06

- **Full Native Quick Look (`Space` / `⌘Y`) & Preview.app Handoff (`⌘O`)**: Restored full trackpad pinch zoom, Live Text copy, Markup annotation, `↑`/`↓` live switching, and APFS copy-on-write temporary clones to protect the content-addressed asset store.
- **Panel Hierarchy, Recovery & Local Backups**: Inline search filters (type/time/source app), `⌘I` details inspector, `⌥⌘E` content editing, missing file relink & permanent-group portable local copies, iCloud sync retry details, and `.clipkitbackup` export/restore.

## [1.10.0 – 1.12.1] - 2026-12-05

- **macOS 27 Native Settings Hub**: 8-pane `NavigationSplitView` Settings window with sidebar search, glass transparency slider (0–100%), panel placement memory (mouse cursor / caret / remembered position), and 9 curated MIT/CC0 copy sound effects.
- **MacBook Notch Two-Wing Notifications**: Non-activating copy/paste/error wing alerts anchored to the physical camera notch.
- **Atomic Batch Paste & Unavailable Item Feedback**: Single-shot batch paste payloads (text merge, native multi-file URLs, rich mixed `RTFD + HTML + PlainText`), inline missing-file banner with locator & removal, and iCloud folder size/count safeguards.

## [1.0.0 – 1.9.x] - 2026-12-04

- Initial macOS 27 pure-native architecture (`Swift 6.4` + `SwiftUI` + minimal `AppKit`, zero third-party dependencies).
- Liquid Glass single-column floating panel (`⌘~`), character-level Pinyin / initials / polyphone / numeric fuzzy search with title-first weighting, SQLite3 WAL + SHA-256 content-addressed asset store, permanent groups with Touch ID deletion guard, auto-purge scheduler, Vision OCR, and serverless iCloud Drive atomic sync engine.
