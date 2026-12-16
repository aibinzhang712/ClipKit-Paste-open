# Contributing to ClipKit Paste / 贡献指南

Thank you for your interest in contributing to **ClipKit Paste**!

感谢你对 **ClipKit Paste** 开源项目的关注与支持！

---

## Development Environment / 开发环境

- **OS & SDK**: macOS 27.0+ (Apple Silicon recommended), Xcode 27.2+ with **Swift 6.4+** (`swift-tools-version: 6.0`).
- **Zero Third-Party Swift Dependencies**: ClipKit Paste intentionally depends exclusively on Apple system frameworks (`SwiftUI`, `AppKit`, `Carbon`, `Vision`, `Translation`, `LocalAuthentication`, `QuickLookUI`, `ServiceManagement`, and system `sqlite3`). Please open an issue to discuss before proposing any external Swift package dependency.

---

## Local Build, Test & Packaging Workflow / 本地开发与验证流程

```bash
# 1. Run unit and regression tests
xcrun swift test

# 2. Build Release binary and assemble signed .app bundle (dist/.artifacts/ClipKit Paste.app)
./scripts/build_app.sh

# 3. Package formal Retina DMG installer (dist/ClipKit-Paste-<version>.dmg)
./scripts/build_dmg.sh
```

Build outputs (`.build/`, `dist/`, `*.app/`, `*.dmg`) are excluded via `.gitignore` and must never be committed to Git.

---

## Code & Privacy Hygiene / 代码与隐私规范

- **Never commit personal or proprietary assets**: Do not commit real clipboard databases (`*.sqlite`), personal `/Users/<name>/...` paths, real customer/company data, API tokens, or proprietary third-party audio/artwork.
- **Use synthetic fixtures in tests**: All unit and UI tests must use isolated temporary directories, unique `UserDefaults` suites, and synthetic Chinese/English sample strings.
- **Respect macOS native behavior**: Follow Apple HIG & Liquid Glass layering (avoid glass-on-glass double refraction), respect `accessibilityReduceMotion`, `accessibilityReduceTransparency`, and `colorSchemeContrast`, and preserve non-activating HUD behavior where appropriate.
- **Preserve backward compatibility**: Keep the Bundle ID (`com.aibinzhang.ClipKitPaste`), SQLite schema migrations, `UserDefaults` preference keys, and iCloud Drive package format (`v1/`) backward compatible unless a breaking change is explicitly approved.
- **Respect licensing**: Follow `LICENSE` (Apache-2.0) and `NOTICE`. Any newly added media or audio assets must have permissive open-source / CC0 provenance documented in `NOTICE` / `ATTRIBUTION.md`.

---

## Submitting Pull Requests / 提交规范

1. Fork this repository and create a focused branch from `main`.
2. Follow [Conventional Commits](https://www.conventionalcommits.org/) (`feat:`, `fix:`, `perf:`, `refactor:`, `docs:`, `test:`, `chore:`).
3. Include a concise description of the change, motivation, and local verification results (`xcrun swift test` / `./scripts/build_app.sh`, plus screenshots or recordings for UI updates).
4. Check `git diff --check` before opening the PR.
