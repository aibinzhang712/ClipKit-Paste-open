import Foundation
import Observation
import ServiceManagement

@MainActor
@Observable
public final class AppSettings {
    public static let shared = AppSettings()
    public static let defaultGlassTransparency: Double = 0.70

    private enum Keys {
        static let hotkey = "clipkit.hotkey"
        static let autoPurgePreset = "clipkit.autoPurgePreset"
        static let lastAutoPurgePreset = "clipkit.lastAutoPurgePreset"
        static let customPurgeDays = "clipkit.customPurgeDays"
        static let customPurgeHours = "clipkit.customPurgeHours"
        static let maxTemporaryItems = "clipkit.maxTemporaryItems"
        static let lastTemporaryItemLimit = "clipkit.lastTemporaryItemLimit"
        static let iCloudSyncEnabled = "clipkit.iCloudSyncEnabled"
        static let syncScope = "clipkit.syncScope"
        static let maxSyncFileMB = "clipkit.maxSyncFileMB"
        static let maxSyncRecordMB = "clipkit.maxSyncRecordMB"
        static let maxSyncImageMB = "clipkit.maxSyncImageMB"
        static let ignoreConcealed = "clipkit.ignoreConcealed"
        static let ignoredBundleIds = "clipkit.ignoredBundleIds"
        static let enableOCR = "clipkit.enableOCR"
        static let deviceId = "clipkit.deviceId"
        static let panelWidth = "clipkit.panelWidth"
        static let panelHeight = "clipkit.panelHeight"
        static let panelPositionMode = "clipkit.panelPositionMode"
        static let savedPanelPosition = "clipkit.savedPanelPosition"
        static let cardDensity = "clipkit.cardDensity"
        static let playCopySound = "clipkit.playCopySound"
        static let glassTransparency = "clipkit.glassTransparency"
        static let showMenuBarIcon = "clipkit.showMenuBarIcon"
        static let copySoundStyle = "clipkit.copySoundStyle"
        static let notchCopySuccess = "clipkit.notchCopySuccess"
        static let notchPasteSuccess = "clipkit.notchPasteSuccess"
        static let notchPasteError = "clipkit.notchPasteError"
        static let keepLocalCopyForGroupedFiles = "clipkit.keepLocalCopyForGroupedFiles"
        static let relayAutoPreloadNext = "clipkit.relayAutoPreloadNext"
        static let relayAutoClearSensitive = "clipkit.relayAutoClearSensitive"
        static let relayDefaultCollapsed = "clipkit.relayDefaultCollapsed"
        static let savedRelayPosition = "clipkit.savedRelayPosition"
        static let relayIdleTimeoutSeconds = "clipkit.relayIdleTimeoutSeconds"
        static let lastRelayIdleTimeoutSeconds = "clipkit.lastRelayIdleTimeoutSeconds"
        static let enableHaptics = "clipkit.enableHaptics"
        static let hapticStrength = "clipkit.hapticStrength"
        static let enableQuickSlots = "clipkit.enableQuickSlots"
        static let quickSlotBindings = "clipkit.quickSlotBindings"
        static let ignoreShortTextMinLength = "clipkit.ignoreShortTextMinLength"
        static let maxCaptureImageMB = "clipkit.maxCaptureImageMB"
    }

    private let defaults: UserDefaults

    public let deviceId: String
    @ObservationIgnored public var onSyncConfigChanged: (() -> Void)? = nil
    @ObservationIgnored public var onGlassTransparencyChanged: ((Double) -> Void)? = nil
    @ObservationIgnored var onNotchNotificationSettingsChanged: (() -> Void)?

    public var notchCopySuccess: Bool {
        didSet {
            defaults.set(notchCopySuccess, forKey: Keys.notchCopySuccess)
            onNotchNotificationSettingsChanged?()
        }
    }

    public var notchPasteSuccess: Bool {
        didSet {
            defaults.set(notchPasteSuccess, forKey: Keys.notchPasteSuccess)
            onNotchNotificationSettingsChanged?()
        }
    }

    public var notchPasteError: Bool {
        didSet {
            defaults.set(notchPasteError, forKey: Keys.notchPasteError)
            onNotchNotificationSettingsChanged?()
        }
    }

    func allowsNotchNotification(_ kind: ClipboardNotice.Kind) -> Bool {
        switch kind {
        case .copySuccess: return notchCopySuccess
        case .pasteSuccess: return notchPasteSuccess
        case .pasteError: return notchPasteError
        case .capturePaused, .captureResumed: return true
        }
    }

    public var glassTransparency: Double {
        didSet {
            let value = glassTransparency.isFinite ? min(max(glassTransparency, 0), 1) : Self.defaultGlassTransparency
            if value != glassTransparency { glassTransparency = value }
            defaults.set(value, forKey: Keys.glassTransparency)
            onGlassTransparencyChanged?(value)
        }
    }

    public var hotkey: HotkeyBinding {
        didSet {
            if let data = try? JSONEncoder().encode(hotkey) {
                defaults.set(data, forKey: Keys.hotkey)
            }
        }
    }

    public var autoPurgePreset: String {
        didSet {
            defaults.set(autoPurgePreset, forKey: Keys.autoPurgePreset)
            if autoPurgePreset != "never" { lastAutoPurgePreset = autoPurgePreset }
        }
    }

    public var lastAutoPurgePreset: String {
        didSet { defaults.set(lastAutoPurgePreset, forKey: Keys.lastAutoPurgePreset) }
    }

    public var customPurgeDays: Int {
        didSet {
            let clamped = min(max(customPurgeDays, 1), 365)
            if clamped != customPurgeDays { customPurgeDays = clamped }
            defaults.set(clamped, forKey: Keys.customPurgeDays)
        }
    }

    public var customPurgeHours: Int {
        didSet {
            let clamped = min(max(customPurgeHours, 1), 8_760)
            if clamped != customPurgeHours { customPurgeHours = clamped }
            defaults.set(clamped, forKey: Keys.customPurgeHours)
        }
    }

    public var maxTemporaryItems: Int {
        didSet {
            if maxTemporaryItems < 0 { maxTemporaryItems = 0 }
            defaults.set(maxTemporaryItems, forKey: Keys.maxTemporaryItems)
            if maxTemporaryItems > 0 { lastTemporaryItemLimit = maxTemporaryItems }
        }
    }

    public var lastTemporaryItemLimit: Int {
        didSet { defaults.set(lastTemporaryItemLimit, forKey: Keys.lastTemporaryItemLimit) }
    }

    public var iCloudSyncEnabled: Bool {
        didSet {
            defaults.set(iCloudSyncEnabled, forKey: Keys.iCloudSyncEnabled)
            if oldValue != iCloudSyncEnabled {
                onSyncConfigChanged?()
            }
        }
    }

    public var syncScope: SyncScope {
        didSet {
            defaults.set(syncScope.rawValue, forKey: Keys.syncScope)
            if oldValue != syncScope {
                onSyncConfigChanged?()
            }
        }
    }

    public var maxSyncImageMB: Int {
        didSet { defaults.set(maxSyncImageMB, forKey: Keys.maxSyncImageMB) }
    }

    public var maxSyncFileMB: Int {
        didSet {
            defaults.set(maxSyncFileMB, forKey: Keys.maxSyncFileMB)
            if oldValue != maxSyncFileMB { onSyncConfigChanged?() }
        }
    }
    public var maxSyncRecordMB: Int {
        didSet {
            defaults.set(maxSyncRecordMB, forKey: Keys.maxSyncRecordMB)
            if oldValue != maxSyncRecordMB { onSyncConfigChanged?() }
        }
    }
    public var fileSyncLimits: FileSyncLimits { FileSyncLimits(maximumFileMB: maxSyncFileMB, maximumRecordMB: maxSyncRecordMB) }

    public var ignoreConcealed: Bool {
        didSet { defaults.set(ignoreConcealed, forKey: Keys.ignoreConcealed) }
    }

    public var ignoredBundleIds: [String] {
        didSet { defaults.set(ignoredBundleIds, forKey: Keys.ignoredBundleIds) }
    }

    public var enableOCR: Bool {
        didSet { defaults.set(enableOCR, forKey: Keys.enableOCR) }
    }

    public var keepLocalCopyForGroupedFiles: Bool {
        didSet { defaults.set(keepLocalCopyForGroupedFiles, forKey: Keys.keepLocalCopyForGroupedFiles) }
    }

    public var relayAutoPreloadNext: Bool {
        didSet { defaults.set(relayAutoPreloadNext, forKey: Keys.relayAutoPreloadNext) }
    }

    public var relayAutoClearSensitive: Bool {
        didSet { defaults.set(relayAutoClearSensitive, forKey: Keys.relayAutoClearSensitive) }
    }

    public var relayDefaultCollapsed: Bool {
        didSet { defaults.set(relayDefaultCollapsed, forKey: Keys.relayDefaultCollapsed) }
    }

    public var savedRelayPosition: SavedPanelPosition? {
        didSet {
            if let savedRelayPosition, let data = try? JSONEncoder().encode(savedRelayPosition) {
                defaults.set(data, forKey: Keys.savedRelayPosition)
            } else {
                defaults.removeObject(forKey: Keys.savedRelayPosition)
            }
        }
    }

    public var relayIdleTimeoutSeconds: Int {
        didSet {
            let normalized = relayIdleTimeoutSeconds <= 0 ? 0 : min(max(relayIdleTimeoutSeconds, 5), 600)
            if normalized != relayIdleTimeoutSeconds { relayIdleTimeoutSeconds = normalized }
            defaults.set(normalized, forKey: Keys.relayIdleTimeoutSeconds)
            if normalized > 0 { lastRelayIdleTimeoutSeconds = normalized }
        }
    }

    public var lastRelayIdleTimeoutSeconds: Int {
        didSet {
            let clamped = min(max(lastRelayIdleTimeoutSeconds, 5), 600)
            if clamped != lastRelayIdleTimeoutSeconds { lastRelayIdleTimeoutSeconds = clamped }
            defaults.set(clamped, forKey: Keys.lastRelayIdleTimeoutSeconds)
        }
    }

    public var panelWidth: Double {
        didSet {
            let clamped = min(max(panelWidth, Double(WindowAnchorCalculator.minMainPanelSize.width)), Double(WindowAnchorCalculator.maxMainPanelSize.width))
            if clamped != panelWidth { panelWidth = clamped }
            defaults.set(clamped, forKey: Keys.panelWidth)
        }
    }

    public var panelHeight: Double {
        didSet {
            let clamped = min(max(panelHeight, Double(WindowAnchorCalculator.minMainPanelSize.height)), Double(WindowAnchorCalculator.maxMainPanelSize.height))
            if clamped != panelHeight { panelHeight = clamped }
            defaults.set(clamped, forKey: Keys.panelHeight)
        }
    }

    public var cardDensity: CardDensityMode {
        didSet { defaults.set(cardDensity.rawValue, forKey: Keys.cardDensity) }
    }

    public var panelPositionMode: PanelPositionMode {
        didSet { defaults.set(panelPositionMode.rawValue, forKey: Keys.panelPositionMode) }
    }

    public var savedPanelPosition: SavedPanelPosition? {
        didSet {
            if let savedPanelPosition, let data = try? JSONEncoder().encode(savedPanelPosition) {
                defaults.set(data, forKey: Keys.savedPanelPosition)
            } else {
                defaults.removeObject(forKey: Keys.savedPanelPosition)
            }
        }
    }

    public var playCopySound: Bool {
        didSet { defaults.set(playCopySound, forKey: Keys.playCopySound) }
    }

    public var copySoundStyle: String {
        didSet { defaults.set(copySoundStyle, forKey: Keys.copySoundStyle) }
    }

    /// The menu bar item is optional. `LSUIElement` already keeps the app out of the
    /// Dock, and the global hotkey plus the panel's own gear cover every entry point,
    /// so the icon costs a permanent slot in the menu bar for no exclusive function.
    public var showMenuBarIcon: Bool {
        didSet { defaults.set(showMenuBarIcon, forKey: Keys.showMenuBarIcon) }
    }

    public var enableHaptics: Bool {
        didSet { defaults.set(enableHaptics, forKey: Keys.enableHaptics) }
    }

    public var hapticStrength: HapticStrength {
        didSet { defaults.set(hapticStrength.rawValue, forKey: Keys.hapticStrength) }
    }

    public var enableQuickSlots: Bool {
        didSet { defaults.set(enableQuickSlots, forKey: Keys.enableQuickSlots) }
    }

    /// Maps slot 1...9 to bound `ClipItem.id`.
    public var quickSlotBindings: [Int: UUID] {
        didSet {
            let stringMap = Dictionary(uniqueKeysWithValues: quickSlotBindings.map { (String($0.key), $0.value.uuidString) })
            if let data = try? JSONEncoder().encode(stringMap) {
                defaults.set(data, forKey: Keys.quickSlotBindings)
            }
        }
    }

    /// 0 = disabled; otherwise ignore plain text shorter than or equal to this trimmed char count.
    public var ignoreShortTextMinLength: Int {
        didSet {
            let clamped = min(max(ignoreShortTextMinLength, 0), 10)
            if clamped != ignoreShortTextMinLength { ignoreShortTextMinLength = clamped }
            defaults.set(clamped, forKey: Keys.ignoreShortTextMinLength)
        }
    }

    /// 0 = unlimited; otherwise skip capturing images larger than N MB.
    public var maxCaptureImageMB: Int {
        didSet {
            let clamped = min(max(maxCaptureImageMB, 0), 200)
            if clamped != maxCaptureImageMB { maxCaptureImageMB = clamped }
            defaults.set(clamped, forKey: Keys.maxCaptureImageMB)
        }
    }

    public var rememberedPanelSize: CGSize {
        CGSize(width: panelWidth, height: panelHeight)
    }

    public func savePanelSize(_ size: CGSize) {
        panelWidth = Double(size.width)
        panelHeight = Double(size.height)
    }

    public func resetPanelSizeToDefault() {
        panelWidth = Double(WindowAnchorCalculator.mainPanelSize.width)
        panelHeight = Double(WindowAnchorCalculator.mainPanelSize.height)
    }

    public var autoPurgeOption: AutoPurgeOption {
        purgeOption(for: autoPurgePreset)
    }

    public var rememberedAutoPurgeOption: AutoPurgeOption {
        purgeOption(for: autoPurgePreset == "never" ? lastAutoPurgePreset : autoPurgePreset)
    }

    private func purgeOption(for preset: String) -> AutoPurgeOption {
        switch preset {
        case "1h": return .oneHour
        case "24h": return .twentyFourHours
        case "3d": return .threeDays
        case "7d": return .sevenDays
        case "14d": return .fourteenDays
        case "30d": return .thirtyDays
        case "90d": return .ninetyDays
        case "custom": return .customDays(customPurgeDays)
        case "customHours": return .customHours(customPurgeHours)
        case "never": return .never
        default: return .sevenDays
        }
    }

    public var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval }
        set {
            do {
                launchAtLoginError = nil
                if newValue {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                launchAtLoginError = "无法更新登录项：\(error.localizedDescription)"
            }
        }
    }

    public private(set) var launchAtLoginError: String?

    public var launchAtLoginNeedsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.notchCopySuccess = defaults.object(forKey: Keys.notchCopySuccess) == nil ? true : defaults.bool(forKey: Keys.notchCopySuccess)
        self.notchPasteSuccess = defaults.object(forKey: Keys.notchPasteSuccess) == nil ? true : defaults.bool(forKey: Keys.notchPasteSuccess)
        self.notchPasteError = defaults.object(forKey: Keys.notchPasteError) == nil ? true : defaults.bool(forKey: Keys.notchPasteError)
        // Hidden by default: the status item used to occupy a permanent menu bar slot
        // while offering nothing the hotkey and the in-panel gear did not already cover.
        self.showMenuBarIcon = defaults.object(forKey: Keys.showMenuBarIcon) == nil ? false : defaults.bool(forKey: Keys.showMenuBarIcon)
        let savedTransparency = (defaults.object(forKey: Keys.glassTransparency) as? NSNumber)?.doubleValue ?? Self.defaultGlassTransparency
        self.glassTransparency = savedTransparency.isFinite ? min(max(savedTransparency, 0), 1) : Self.defaultGlassTransparency


        if let existing = defaults.string(forKey: Keys.deviceId), !existing.isEmpty {
            self.deviceId = existing
        } else {
            let created = UUID().uuidString
            defaults.set(created, forKey: Keys.deviceId)
            self.deviceId = created
        }

        if let data = defaults.data(forKey: Keys.hotkey),
           let decoded = try? JSONDecoder().decode(HotkeyBinding.self, from: data) {
            self.hotkey = decoded
        } else {
            self.hotkey = .defaultCommandGrave
        }

        self.lastAutoPurgePreset = defaults.string(forKey: Keys.lastAutoPurgePreset) ?? "7d"
        self.autoPurgePreset = defaults.string(forKey: Keys.autoPurgePreset) ?? "7d"
        let savedDays = defaults.integer(forKey: Keys.customPurgeDays)
        self.customPurgeDays = savedDays > 0 ? min(max(savedDays, 1), 365) : 7
        let savedHours = defaults.integer(forKey: Keys.customPurgeHours)
        self.customPurgeHours = savedHours > 0 ? min(max(savedHours, 1), 8_760) : 1
        let savedMax = defaults.object(forKey: Keys.maxTemporaryItems) as? Int
        self.lastTemporaryItemLimit = max(1, defaults.object(forKey: Keys.lastTemporaryItemLimit) as? Int ?? savedMax ?? 1000)
        self.maxTemporaryItems = max(0, savedMax ?? 1000)

        if defaults.object(forKey: Keys.iCloudSyncEnabled) != nil {
            self.iCloudSyncEnabled = defaults.bool(forKey: Keys.iCloudSyncEnabled)
        } else {
            self.iCloudSyncEnabled = true
        }

        if let rawScope = defaults.string(forKey: Keys.syncScope),
           let decodedScope = SyncScope(rawValue: rawScope) {
            self.syncScope = decodedScope
        } else {
            self.syncScope = .persistentGroupsOnly
        }

        let savedMB = defaults.integer(forKey: Keys.maxSyncImageMB)
        self.maxSyncImageMB = savedMB > 0 ? savedMB : 10
        let fileMB = defaults.integer(forKey: Keys.maxSyncFileMB)
        let recordMB = defaults.integer(forKey: Keys.maxSyncRecordMB)
        self.maxSyncFileMB = fileMB > 0 ? min(fileMB, 5120) : 100
        self.maxSyncRecordMB = recordMB > 0 ? min(recordMB, 10240) : 500

        if defaults.object(forKey: Keys.ignoreConcealed) != nil {
            self.ignoreConcealed = defaults.bool(forKey: Keys.ignoreConcealed)
        } else {
            self.ignoreConcealed = true
        }

        self.ignoredBundleIds = defaults.stringArray(forKey: Keys.ignoredBundleIds) ?? [
            "com.1password.1password",
            "com.agilebits.onepassword7",
            "com.apple.Passwords",
            "com.apple.keychainaccess",
            "com.bitwarden.desktop"
        ]

        if defaults.object(forKey: Keys.enableOCR) != nil {
            self.enableOCR = defaults.bool(forKey: Keys.enableOCR)
        } else {
            self.enableOCR = false
        }

        if defaults.object(forKey: Keys.keepLocalCopyForGroupedFiles) != nil {
            self.keepLocalCopyForGroupedFiles = defaults.bool(forKey: Keys.keepLocalCopyForGroupedFiles)
        } else {
            self.keepLocalCopyForGroupedFiles = true
        }

        if defaults.object(forKey: Keys.relayAutoPreloadNext) != nil {
            self.relayAutoPreloadNext = defaults.bool(forKey: Keys.relayAutoPreloadNext)
        } else {
            self.relayAutoPreloadNext = true
        }

        if defaults.object(forKey: Keys.relayAutoClearSensitive) != nil {
            self.relayAutoClearSensitive = defaults.bool(forKey: Keys.relayAutoClearSensitive)
        } else {
            self.relayAutoClearSensitive = true
        }

        if defaults.object(forKey: Keys.relayDefaultCollapsed) != nil {
            self.relayDefaultCollapsed = defaults.bool(forKey: Keys.relayDefaultCollapsed)
        } else {
            self.relayDefaultCollapsed = true
        }

        self.savedRelayPosition = defaults.data(forKey: Keys.savedRelayPosition)
            .flatMap { try? JSONDecoder().decode(SavedPanelPosition.self, from: $0) }

        let savedRelayIdle = defaults.object(forKey: Keys.relayIdleTimeoutSeconds) as? Int
        let savedLastRelayIdle = defaults.object(forKey: Keys.lastRelayIdleTimeoutSeconds) as? Int
        let resolvedLastRelayIdle = min(max(savedLastRelayIdle ?? ((savedRelayIdle ?? 0) > 0 ? savedRelayIdle! : 30), 5), 600)
        self.lastRelayIdleTimeoutSeconds = resolvedLastRelayIdle
        if let savedRelayIdle {
            self.relayIdleTimeoutSeconds = savedRelayIdle <= 0 ? 0 : min(max(savedRelayIdle, 5), 600)
        } else {
            self.relayIdleTimeoutSeconds = 30
        }

        let savedW = defaults.double(forKey: Keys.panelWidth)
        self.panelPositionMode = defaults.string(forKey: Keys.panelPositionMode)
            .flatMap(PanelPositionMode.init(rawValue:)) ?? .cursor
        self.savedPanelPosition = defaults.data(forKey: Keys.savedPanelPosition)
            .flatMap { try? JSONDecoder().decode(SavedPanelPosition.self, from: $0) }
        self.panelWidth = savedW >= Double(WindowAnchorCalculator.minMainPanelSize.width)
            ? min(savedW, Double(WindowAnchorCalculator.maxMainPanelSize.width))
            : Double(WindowAnchorCalculator.mainPanelSize.width)

        let savedH = defaults.double(forKey: Keys.panelHeight)
        self.panelHeight = savedH >= Double(WindowAnchorCalculator.minMainPanelSize.height)
            ? min(savedH, Double(WindowAnchorCalculator.maxMainPanelSize.height))
            : Double(WindowAnchorCalculator.mainPanelSize.height)

        if let rawDensity = defaults.string(forKey: Keys.cardDensity),
           let parsedDensity = CardDensityMode(rawValue: rawDensity) {
            self.cardDensity = parsedDensity
        } else {
            self.cardDensity = .standard
        }

        if defaults.object(forKey: Keys.playCopySound) != nil {
            self.playCopySound = defaults.bool(forKey: Keys.playCopySound)
        } else {
            self.playCopySound = true
        }

        self.copySoundStyle = defaults.string(forKey: Keys.copySoundStyle) ?? CopySoundStyle.minimalCopy.rawValue
        self.enableHaptics = defaults.object(forKey: Keys.enableHaptics) == nil ? true : defaults.bool(forKey: Keys.enableHaptics)
        self.hapticStrength = HapticStrength(rawValue: defaults.string(forKey: Keys.hapticStrength) ?? "") ?? .strong
        self.enableQuickSlots = defaults.object(forKey: Keys.enableQuickSlots) == nil ? true : defaults.bool(forKey: Keys.enableQuickSlots)
        if let slotData = defaults.data(forKey: Keys.quickSlotBindings),
           let decodedMap = try? JSONDecoder().decode([String: String].self, from: slotData) {
            var parsed: [Int: UUID] = [:]
            for (k, v) in decodedMap {
                if let slot = Int(k), (1...9).contains(slot), let uuid = UUID(uuidString: v) {
                    parsed[slot] = uuid
                }
            }
            self.quickSlotBindings = parsed
        } else {
            self.quickSlotBindings = [:]
        }
        self.ignoreShortTextMinLength = min(max(defaults.integer(forKey: Keys.ignoreShortTextMinLength), 0), 10)
        self.maxCaptureImageMB = min(max(defaults.integer(forKey: Keys.maxCaptureImageMB), 0), 200)
    }
}
