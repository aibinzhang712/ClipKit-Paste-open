## Summary / 改动说明

<!-- Describe what this PR changes and why. -->

## Verification / 验证记录

- [ ] `xcrun swift test` passed
- [ ] `./scripts/build_app.sh` passed
- [ ] `./scripts/build_dmg.sh` verified (if packaging, Info.plist, or resources changed)
- [ ] `git diff --check` clean

## Privacy & Compatibility Checklist / 隐私与兼容自检

- [ ] No real passwords, clipboard databases, proprietary third-party media, or personal `/Users/...` paths included
- [ ] Existing Bundle ID, SQLite schema compatibility, and `UserDefaults` keys preserved (or migration documented)
- [ ] `CHANGELOG.md` / README updated if user-facing behavior changed
