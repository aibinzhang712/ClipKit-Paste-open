import AppKit
import SwiftUI
@preconcurrency import Translation

enum TranslationTargetChoice: String, CaseIterable, Identifiable {
    case auto = "auto"
    case zhHans = "zh-Hans"
    case enUS = "en-US"
    case jaJP = "ja-JP"
    case koKR = "ko-KR"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "自动 (中⇄英)"
        case .zhHans: return "简体中文"
        case .enUS: return "English"
        case .jaJP: return "日本語"
        case .koKR: return "한국어"
        }
    }
}

/// Shared offline translation helper used by both the Dynamic Island drawer and the non-notch panel fallback.
enum ClipOfflineTranslator {
    @MainActor
    static func prepareSourceText(for item: ClipItem, viewModel: ClipStoreViewModel) async -> Result<String, TranslationPrepError> {
        if item.contentType == .image {
            let existingOCR = item.ocrText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !existingOCR.isEmpty {
                return .success(existingOCR)
            }
            guard let sha = item.assetSha256 else {
                return .failure(.missingImage)
            }
            let imageURL = viewModel.assetStore.assetURL(sha256: sha, ext: item.assetExt ?? "png")
            let recognized = await VisionOCRService.recognizeText(fromImageAt: imageURL)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !recognized.isEmpty else {
                return .failure(.emptyOCR)
            }
            let store = viewModel.store
            let itemId = item.id
            let updated = await Task.detached(priority: .utility) { () -> ClipItem? in
                try? store.updateOCR(itemId: itemId, ocrText: recognized)
                return store.item(id: itemId)
            }.value
            if let updated {
                viewModel.applyLocalItemUpsert(updated)
            }
            return .success(recognized)
        } else {
            let trimmed = item.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? .failure(.emptyText) : .success(trimmed)
        }
    }

    enum TranslationPrepError: Error {
        case missingImage, emptyOCR, emptyText

        var message: String {
            switch self {
            case .missingImage: return "找不到原图文件，无法识别文字。"
            case .emptyOCR: return "未在图片中识别到可翻译的文字。"
            case .emptyText: return "当前内容为空，没有可翻译的文本。"
            }
        }
    }

    @MainActor
    static func translateLines(_ text: String, using session: TranslationSession) async throws -> String {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var requests: [TranslationSession.Request] = []
        for (idx, line) in lines.enumerated() where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            requests.append(.init(sourceText: line, clientIdentifier: String(idx)))
        }
        guard !requests.isEmpty else { return "" }
        let responses = try await session.translations(from: requests)
        for response in responses {
            if let idStr = response.clientIdentifier, let idx = Int(idStr), lines.indices.contains(idx) {
                lines[idx] = response.targetText
            }
        }
        return lines.joined(separator: "\n")
    }

    static func resolveLanguages(
        for text: String,
        choice: TranslationTargetChoice
    ) -> (Locale.Language?, Locale.Language, String) {
        let hasCJK = text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
        }
        switch choice {
        case .auto:
            if hasCJK {
                return (.init(identifier: "zh-Hans"), .init(identifier: "en-US"), "中 → 英")
            } else {
                return (.init(identifier: "en-US"), .init(identifier: "zh-Hans"), "英 → 中")
            }
        case .zhHans:
            return (nil, .init(identifier: "zh-Hans"), "→ 中文")
        case .enUS:
            return (nil, .init(identifier: "en-US"), "→ English")
        case .jaJP:
            return (nil, .init(identifier: "ja-JP"), "→ 日本語")
        case .koKR:
            return (nil, .init(identifier: "ko-KR"), "→ 한국어")
        }
    }
}

/// Embedded Liquid Glass overlay for offline on-device Apple Translation (`⌘T`) on non-notch displays.
struct InlineTranslationOverlayView: View {
    let item: ClipItem
    @Bindable var viewModel: ClipStoreViewModel
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var targetChoice: TranslationTargetChoice = .auto
    @State private var sourceText: String = ""
    @State private var translatedText: String = ""
    @State private var errorMessage: String? = nil
    @State private var isLoading: Bool = false
    @State private var resolvedDirectionLabel: String = ""
    @State private var translationConfig: TranslationSession.Configuration? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerBar

            if isLoading && translatedText.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(item.contentType == .image && (item.ocrText ?? "").isEmpty ? "正在识别图片文字并离线翻译…" : "正在本机离线翻译…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.vertical, 14)
            } else if let errorMessage {
                VStack(alignment: .leading, spacing: 6) {
                    Label("无法完成翻译", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(ClipPalette.warning)
                    Text(errorMessage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if !sourceText.isEmpty {
                            Text(sourceText)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        Divider().opacity(0.5)

                        Text(translatedText.isEmpty ? "等待翻译结果…" : translatedText)
                            .font(.system(size: 13))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(10)
                }
                .frame(maxHeight: 170)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(colorScheme == .dark ? Color.black.opacity(0.24) : Color.white.opacity(0.68))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08), lineWidth: 0.6)
                )
            }

            footerActions
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            ClipPalette.batchBarTopHighlight(colorScheme),
                            ClipPalette.batchBarStroke(colorScheme)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.8
                )
        )
        .clipElevation(.floating, scheme: colorScheme)
        .translationTask(translationConfig) { session in
            let text = await MainActor.run { sourceText }
            guard !text.isEmpty else { return }
            do {
                let joined = try await ClipOfflineTranslator.translateLines(text, using: session)
                await MainActor.run {
                    translatedText = joined
                    isLoading = false
                    errorMessage = nil
                    HapticService.levelChange()
                }
            } catch is CancellationError {
                // Cancelled due to closing or switching target language
            } catch {
                await MainActor.run {
                    isLoading = false
                    errorMessage = "请确认系统「设置 → 通用 → 语言与地区 → 翻译语言」已下载对应离线包。（\(error.localizedDescription)）"
                }
            }
        }
        .task(id: "\(item.id.uuidString)-\(targetChoice.rawValue)") {
            await prepareAndTriggerTranslation()
        }
    }

    private var headerBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "translate")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.accentColor)

            Text("离线翻译")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)

            if !resolvedDirectionLabel.isEmpty {
                Text(resolvedDirectionLabel)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.06), in: Capsule())
            }

            Spacer(minLength: 4)

            Menu {
                ForEach(TranslationTargetChoice.allCases) { choice in
                    Button {
                        targetChoice = choice
                        HapticService.alignment()
                    } label: {
                        HStack {
                            Text(choice.label)
                            if targetChoice == choice {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(targetChoice.label)
                        .font(.system(size: 11, weight: .medium))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8.5))
                }
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.accentColor.opacity(0.12), in: Capsule())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .background(Color.primary.opacity(0.06), in: Circle())
            }
            .buttonStyle(.plain)
            .help("关闭翻译 (Esc)")
        }
    }

    private var footerActions: some View {
        HStack(spacing: 8) {
            Text("Apple 本机离线框架")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)

            Spacer(minLength: 4)

            Button("仅复制译文") {
                viewModel.dispatchSynthesizedPlainText(translatedText, sourceItem: item, copyOnly: true, haptic: .levelChange)
                onClose()
            }
            .controlSize(.small)
            .disabled(translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isLoading)

            Button("直接粘贴译文") {
                viewModel.dispatchSynthesizedPlainText(translatedText, sourceItem: item, copyOnly: false, haptic: .levelChange)
                onClose()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isLoading)
        }
    }

    @MainActor
    private func prepareAndTriggerTranslation() async {
        errorMessage = nil
        translatedText = ""
        isLoading = true

        switch await ClipOfflineTranslator.prepareSourceText(for: item, viewModel: viewModel) {
        case .failure(let prepError):
            isLoading = false
            errorMessage = prepError.message
            return
        case .success(let textToTranslate):
            sourceText = textToTranslate
            let (sourceLang, targetLang, directionDesc) = ClipOfflineTranslator.resolveLanguages(for: textToTranslate, choice: targetChoice)
            resolvedDirectionLabel = directionDesc

            if translationConfig?.source == sourceLang && translationConfig?.target == targetLang {
                translationConfig?.invalidate()
            } else {
                translationConfig = TranslationSession.Configuration(source: sourceLang, target: targetLang)
            }
        }
    }
}
