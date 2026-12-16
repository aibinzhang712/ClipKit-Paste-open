import Darwin
import Foundation
import ImageIO
import Vision

public enum VisionOCRService {
    /// Serial queue with `.workItem` autorelease draining.
    /// In the packaged `ClipKit Paste.app`, each OCR request runs in a short-lived `ClipKitPaste --ocr-worker`
    /// subprocess that `_exit(0)`s immediately after writing recognized text to stdout, guaranteeing that
    /// Apple Vision / Espresso's ~130 MB neural network weight cache NEVER enters the main app process.
    private static let ocrQueue = DispatchQueue(
        label: "com.aibinzhang.ClipKitPaste.ocr",
        qos: .utility,
        autoreleaseFrequency: .workItem
    )

    private final class InFlightRegistry: @unchecked Sendable {
        private let lock = NSLock()
        private var waiters: [String: [CheckedContinuation<String, Never>]] = [:]

        /// Returns `true` if the caller is the leader responsible for running OCR for `key`.
        func register(key: String, continuation: CheckedContinuation<String, Never>) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if waiters[key] != nil {
                waiters[key]?.append(continuation)
                return false
            }
            waiters[key] = [continuation]
            return true
        }

        func finish(key: String, result: String) {
            lock.lock()
            let continuations = waiters.removeValue(forKey: key) ?? []
            lock.unlock()
            for cont in continuations {
                cont.resume(returning: result)
            }
        }
    }

    private static let inFlight = InFlightRegistry()
    private static let maxWorkerOutputBytes = 256 * 1024

    public static func recognizeText(fromImageAt url: URL) async -> String {
        let key = url.standardizedFileURL.path
        return await withCheckedContinuation { continuation in
            guard inFlight.register(key: key, continuation: continuation) else {
                return
            }
            ocrQueue.async {
                let text: String
                if let execURL = Bundle.main.executableURL,
                   execURL.lastPathComponent == "ClipKitPaste",
                   FileManager.default.isExecutableFile(atPath: execURL.path) {
                    text = runOutOfProcessWorker(executableURL: execURL, imageURL: url)
                } else {
                    text = recognizeTextSynchronously(fromImageAt: url)
                }
                malloc_zone_pressure_relief(nil, 0)
                inFlight.finish(key: key, result: text)
            }
        }
    }

    public static func recognizeTextSynchronously(fromImageAt url: URL) -> String {
        autoreleasepool {
            let sourceOpts: [CFString: Any] = [
                kCGImageSourceShouldCache: false,
                kCGImageSourceShouldCacheImmediately: false
            ]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOpts as CFDictionary) else {
                return ""
            }
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048,
                kCGImageSourceShouldCache: false,
                kCGImageSourceShouldCacheImmediately: false
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, 0, sourceOpts as CFDictionary) else {
                return ""
            }

            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            request.usesLanguageCorrection = true
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
                let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                return lines.joined(separator: "\n")
            } catch {
                return ""
            }
        }
    }

    private static func runOutOfProcessWorker(executableURL: URL, imageURL: URL) -> String {
        autoreleasepool {
            let proc = Process()
            proc.executableURL = executableURL
            proc.arguments = ["--ocr-worker", imageURL.path]

            let outPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = FileHandle.nullDevice

            let readHandle = outPipe.fileHandleForReading
            let pipeBuffer = BoundedPipeBuffer(maxBytes: maxWorkerOutputBytes)
            let readGroup = DispatchGroup()

            readGroup.enter()
            DispatchQueue.global(qos: .utility).async {
                defer {
                    try? readHandle.close()
                    readGroup.leave()
                }
                while true {
                    let chunk = (try? readHandle.read(upToCount: 16_384)) ?? Data()
                    if chunk.isEmpty { break }
                    pipeBuffer.append(chunk)
                }
            }

            let timeoutWork = DispatchWorkItem { [weak proc] in
                guard let proc, proc.isRunning else { return }
                let pid = proc.processIdentifier
                proc.terminate()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0) {
                    if proc.isRunning && pid > 0 {
                        kill(pid, SIGKILL)
                    }
                    try? readHandle.close()
                }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 15.0, execute: timeoutWork)

            do {
                try proc.run()
                proc.waitUntilExit()
                timeoutWork.cancel()
                _ = readGroup.wait(timeout: .now() + 2.0)

                let data = pipeBuffer.snapshot()

                guard proc.terminationStatus == 0,
                      let text = String(data: data, encoding: .utf8) else {
                    return ""
                }
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            } catch {
                timeoutWork.cancel()
                try? readHandle.close()
                return ""
            }
        }
    }
}

private final class BoundedPipeBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let maxBytes: Int
    private var data = Data()

    init(maxBytes: Int) {
        self.maxBytes = maxBytes
    }

    func append(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard data.count < maxBytes else { return }
        let remaining = maxBytes - data.count
        data.append(chunk.prefix(remaining))
    }

    func snapshot() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}
