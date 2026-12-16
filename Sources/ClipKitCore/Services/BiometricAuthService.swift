import AppKit
import Foundation
import LocalAuthentication
import Observation

public enum BiometricAuthOutcome: Equatable, Sendable {
    case authenticated
    case cancelled
    case failed(String)
}

public enum BiometricAuthSurface: Equatable, Sendable {
    case mainPanel
    case settings

    public var supportsEmbeddedGlyph: Bool {
        self == .mainPanel
    }

    public var hasInlineFeedback: Bool {
        self == .mainPanel
    }
}

public enum BiometricAuthStage: Equatable, Sendable {
    case awaitingTouch
    case systemPrompt
    case succeeded
    case failed(String)
}

public struct BiometricAuthSession: Identifiable {
    public let id: UUID
    public let surface: BiometricAuthSurface
    public var context: LAContext?
    public var stage: BiometricAuthStage
    public let biometryType: LABiometryType
    public let verb: String
    public let detail: String
}

/// Coordinates macOS-native embedded Touch ID (`LAAuthenticationView`) with automatic
/// fallback to system `LAPolicy.deviceOwnerAuthentication` (Touch ID / Apple Watch / Mac login password).
@MainActor
@Observable
public final class BiometricAuthService {
    public private(set) var session: BiometricAuthSession?

    public var isAuthenticating: Bool {
        session != nil
    }

    private var activeContext: LAContext?
    private var embeddedHostReady = false
    private var hostWaitContinuation: CheckedContinuation<Bool, Never>?
    private var hostWaitTimeoutTask: Task<Void, Never>?
    private var failHoldTask: Task<Void, Never>?
    private var passwordFallbackRequested = false
    private var userCancelled = false

    public init() {}

    public func session(for surface: BiometricAuthSurface) -> BiometricAuthSession? {
        session?.surface == surface ? session : nil
    }

    public func authenticate(
        surface: BiometricAuthSurface,
        verb: String,
        detail: String,
        reason: String
    ) async -> BiometricAuthOutcome {
        guard session == nil else { return .cancelled }

        userCancelled = false
        passwordFallbackRequested = false
        embeddedHostReady = false
        let sessionID = UUID()

        // Step 1: Prefer embedded Touch ID / Apple Watch glyph directly inside the panel
        if surface.supportsEmbeddedGlyph {
            let embeddedContext = LAContext()
            embeddedContext.localizedCancelTitle = "取消"
            var bioError: NSError?
            if embeddedContext.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometricsOrCompanion, error: &bioError) {
                activeContext = embeddedContext
                session = BiometricAuthSession(
                    id: sessionID,
                    surface: surface,
                    context: embeddedContext,
                    stage: .awaitingTouch,
                    biometryType: embeddedContext.biometryType,
                    verb: verb,
                    detail: detail
                )

                let hostMounted = await waitForEmbeddedHost(timeout: 0.8)
                if userCancelled {
                    embeddedContext.invalidate()
                    return finish(.cancelled)
                }

                if hostMounted && !passwordFallbackRequested {
                    try? await Task.sleep(for: .milliseconds(180))
                    if userCancelled {
                        embeddedContext.invalidate()
                        return finish(.cancelled)
                    }
                    if passwordFallbackRequested {
                        embeddedContext.invalidate()
                    } else {
                        let startedAt = CFAbsoluteTimeGetCurrent()
                        let evalResult = await evaluate(
                            context: embeddedContext,
                            policy: .deviceOwnerAuthenticationWithBiometricsOrCompanion,
                            reason: reason
                        )
                        let elapsed = CFAbsoluteTimeGetCurrent() - startedAt

                        switch evalResult {
                        case .success(true):
                            if userCancelled { return finish(.cancelled) }
                            return await succeed(surface: surface)

                        case .success(false):
                            if userCancelled { return finish(.cancelled) }

                        case .failure(let error):
                            if userCancelled { return finish(.cancelled) }
                            if let laError = error as? LAError {
                                switch laError.code {
                                case .userCancel:
                                    return finish(.cancelled)
                                case .appCancel:
                                    if !passwordFallbackRequested {
                                        return finish(.cancelled)
                                    }
                                case .systemCancel:
                                    if elapsed >= 0.6 {
                                        return finish(.cancelled)
                                    }
                                default:
                                    break
                                }
                            }
                        }
                    }
                } else {
                    embeddedContext.invalidate()
                }
            }
        }

        // Step 2: System modal authentication (Touch ID / Apple Watch / Mac login password)
        if userCancelled {
            return finish(.cancelled)
        }

        let systemContext = LAContext()
        systemContext.localizedCancelTitle = "取消"
        var ownerError: NSError?
        guard systemContext.canEvaluatePolicy(.deviceOwnerAuthentication, error: &ownerError) else {
            let msg = ownerError?.localizedDescription ?? "当前系统环境无法完成身份验证"
            return await fail(surface: surface, sessionID: sessionID, verb: verb, message: "无法验证身份，永久记录已保留：\(msg)")
        }

        activeContext = systemContext
        if var existing = session {
            existing.stage = .systemPrompt
            existing.context = nil
            session = existing
        } else {
            session = BiometricAuthSession(
                id: sessionID,
                surface: surface,
                context: nil,
                stage: .systemPrompt,
                biometryType: systemContext.biometryType,
                verb: verb,
                detail: detail
            )
        }

        let sysResult = await evaluate(
            context: systemContext,
            policy: .deviceOwnerAuthentication,
            reason: reason
        )

        switch sysResult {
        case .success(true):
            if userCancelled { return finish(.cancelled) }
            return await succeed(surface: surface)

        case .success(false):
            return finish(.cancelled)

        case .failure(let error):
            if userCancelled { return finish(.cancelled) }
            if let laError = error as? LAError {
                switch laError.code {
                case .userCancel, .appCancel, .systemCancel:
                    return finish(.cancelled)
                default:
                    return await fail(
                        surface: surface,
                        sessionID: sessionID,
                        verb: verb,
                        message: "身份验证失败，永久记录已保留：\(laError.localizedDescription)"
                    )
                }
            }
            return await fail(
                surface: surface,
                sessionID: sessionID,
                verb: verb,
                message: "身份验证失败，永久记录已保留：\(error.localizedDescription)"
            )
        }
    }

    public func cancel() {
        userCancelled = true
        failHoldTask?.cancel()
        failHoldTask = nil
        resolveHostWait(false)
        activeContext?.invalidate()
    }

    public func usePasswordInstead() {
        guard var current = session, current.stage == .awaitingTouch else { return }
        passwordFallbackRequested = true
        current.stage = .systemPrompt
        current.context = nil
        session = current
        resolveHostWait(false)
        activeContext?.invalidate()
    }

    public func embeddedHostDidMount(sessionID: UUID) {
        guard session?.id == sessionID else { return }
        embeddedHostReady = true
        resolveHostWait(true)
    }

    public func embeddedHostDidUnmount(sessionID: UUID) {
        guard let current = session,
              current.id == sessionID,
              current.stage == .awaitingTouch else { return }
        cancel()
    }

    // MARK: - Private

    private func evaluate(
        context: LAContext,
        policy: LAPolicy,
        reason: String
    ) async -> Result<Bool, Error> {
        await withCheckedContinuation { continuation in
            context.evaluatePolicy(policy, localizedReason: reason) { success, error in
                Task { @MainActor in
                    if let error {
                        continuation.resume(returning: .failure(error))
                    } else {
                        continuation.resume(returning: .success(success))
                    }
                }
            }
        }
    }

    private func waitForEmbeddedHost(timeout: TimeInterval) async -> Bool {
        if embeddedHostReady { return true }
        if userCancelled || passwordFallbackRequested { return false }

        return await withCheckedContinuation { continuation in
            hostWaitContinuation = continuation
            hostWaitTimeoutTask?.cancel()
            hostWaitTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                self?.resolveHostWait(false)
            }
        }
    }

    private func resolveHostWait(_ ready: Bool) {
        hostWaitTimeoutTask?.cancel()
        hostWaitTimeoutTask = nil
        if let continuation = hostWaitContinuation {
            hostWaitContinuation = nil
            continuation.resume(returning: ready)
        }
    }

    private func succeed(surface: BiometricAuthSurface) async -> BiometricAuthOutcome {
        if var current = session {
            current.stage = .succeeded
            current.context = nil
            session = current
        }
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        if surface.hasInlineFeedback {
            try? await Task.sleep(for: .milliseconds(360))
        }
        if userCancelled || Task.isCancelled {
            return finish(.cancelled)
        }
        return finish(.authenticated)
    }

    private func fail(
        surface: BiometricAuthSurface,
        sessionID: UUID,
        verb: String,
        message: String
    ) async -> BiometricAuthOutcome {
        if var current = session {
            current.stage = .failed(message)
            current.context = nil
            session = current
        } else if surface.hasInlineFeedback {
            session = BiometricAuthSession(
                id: sessionID,
                surface: surface,
                context: nil,
                stage: .failed(message),
                biometryType: .none,
                verb: verb,
                detail: message
            )
        }
        if surface.hasInlineFeedback && !userCancelled {
            let hold = Task<Void, Never> { @MainActor in
                _ = try? await Task.sleep(for: .milliseconds(1400))
            }
            failHoldTask = hold
            await hold.value
            failHoldTask = nil
        }
        return finish(.failed(message))
    }

    private func finish(_ outcome: BiometricAuthOutcome) -> BiometricAuthOutcome {
        failHoldTask?.cancel()
        failHoldTask = nil
        resolveHostWait(false)
        activeContext = nil
        session = nil
        embeddedHostReady = false
        passwordFallbackRequested = false
        userCancelled = false
        return outcome
    }
}
