import AppKit
import ClipKitCore
import Darwin

@main
struct ClipKitPasteMain {
    static func main() {
        let args = CommandLine.arguments
        if args.count >= 3, args[1] == "--ocr-worker" {
            let text = VisionOCRService.recognizeTextSynchronously(fromImageAt: URL(fileURLWithPath: args[2]))
            if let data = text.data(using: .utf8), !data.isEmpty {
                FileHandle.standardOutput.write(data)
            }
            fflush(stdout)
            _exit(0)
        }

        MainActor.assumeIsolated {
            let app = NSApplication.shared
            let delegate = ClipAppDelegate()
            app.delegate = delegate
            app.run()
        }
    }
}
