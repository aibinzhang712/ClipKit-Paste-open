import AppKit
import Foundation

public enum CopySoundStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case codexNotification = "codex-notification"
    case codexClassic = "codex-classic"
    case systemGlass = "Glass"
    case minimalCopy = "copy-minimal"
    case glassCopy = "copy-glass"
    case softCopy = "copy-soft"
    case mechanicalCopy = "copy-mechanical"
    case organicCopy = "copy-organic"
    case zenCopy = "copy-zen"
    case studioCopy = "copy-studio"
    case magneticSnap = "copy-snap"
    case bubblePop = "copy-bubble"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .codexNotification: return "Codex 默认完成音"
        case .codexClassic: return "Codex 经典提示音"
        case .systemGlass: return "macOS 系统清脆音 (Glass)"
        case .minimalCopy: return "极简轻点 (Minimal)"
        case .glassCopy: return "通透水晶 (Crystal Glass)"
        case .softCopy: return "柔和轻语 (Soft)"
        case .mechanicalCopy: return "机械微动 (Mechanical)"
        case .organicCopy: return "原木轻敲 (Organic)"
        case .zenCopy: return "禅意清音 (Zen)"
        case .studioCopy: return "录音室清脆 (Studio)"
        case .magneticSnap: return "磁吸咔哒 (Magnetic Snap)"
        case .bubblePop: return "轻盈水泡 (Bubble Pop)"
        }
    }
}

@MainActor
public final class SoundService {
    public static let shared = SoundService()

    private var cachedSounds: [String: NSSound] = [:]
    private var unavailableStyles = Set<CopySoundStyle>()
    private var lastPlayedSound: NSSound?

    private init() {}

    public func playCopySuccess(styleRaw: String) {
        let style = CopySoundStyle(rawValue: styleRaw) ?? .minimalCopy
        guard let sound = loadSound(for: style) else { return }
        if let lastPlayedSound, lastPlayedSound !== sound, lastPlayedSound.isPlaying {
            lastPlayedSound.stop()
        }
        if sound.isPlaying {
            sound.stop()
        }
        sound.volume = 0.72
        sound.play()
        lastPlayedSound = sound
    }

    public func resolveBundledSoundURL(for style: CopySoundStyle) -> URL? {
        guard style != .systemGlass else { return nil }

        if let subURL = Bundle.main.url(forResource: style.rawValue, withExtension: "wav", subdirectory: "Sounds") {
            return subURL
        }
        if let rootURL = Bundle.main.url(forResource: style.rawValue, withExtension: "wav") {
            return rootURL
        }

        switch style {
        case .codexNotification, .codexClassic:
            // Optional local-only lookup if the user already has ChatGPT.app installed.
            // Proprietary third-party audio is never bundled or redistributed; falls back to macOS "Glass".
            let chatGPTURL = URL(fileURLWithPath: "/Applications/ChatGPT.app/Contents/Resources/\(style.rawValue).wav")
            if FileManager.default.fileExists(atPath: chatGPTURL.path) {
                return chatGPTURL
            }
        default:
            break
        }

        // Dev/test fallback for `swift run` / `swift test` without a packaged .app bundle
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Services
            .deletingLastPathComponent() // ClipKitCore
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // Repo root
        let devURL = repoRoot.appendingPathComponent("Resources/Sounds/\(style.rawValue).wav")
        if FileManager.default.fileExists(atPath: devURL.path) {
            return devURL
        }

        return nil
    }

    private func loadSound(for style: CopySoundStyle) -> NSSound? {
        if let existing = cachedSounds[style.rawValue] {
            return existing
        }
        if unavailableStyles.contains(style) {
            return nil
        }

        let resolved: NSSound?
        switch style {
        case .systemGlass:
            resolved = NSSound(named: NSSound.Name("Glass"))
        default:
            if let bundledURL = resolveBundledSoundURL(for: style),
               let s = NSSound(contentsOf: bundledURL, byReference: true) {
                resolved = s
            } else {
                resolved = NSSound(named: NSSound.Name("Glass"))
            }
        }

        if let resolved {
            cachedSounds[style.rawValue] = resolved
        } else {
            unavailableStyles.insert(style)
        }
        return resolved
    }
}
