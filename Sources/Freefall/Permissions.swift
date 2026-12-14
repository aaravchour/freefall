import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import Speech

enum Permissions {
    static var accessibility: Bool { AXIsProcessTrusted() }
    static var screenRecording: Bool { CGPreflightScreenCaptureAccess() }
    static var microphone: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }
    static var speech: Bool { SFSpeechRecognizer.authorizationStatus() == .authorized }

    static var summary: String {
        func mark(_ ok: Bool) -> String { ok ? "✓" : "✗" }
        return "Accessibility \(mark(accessibility))  Screen \(mark(screenRecording))  Mic \(mark(microphone))  Speech \(mark(speech))"
    }

    static var allGranted: Bool { accessibility && screenRecording && microphone && speech }

    /// Asks a fresh copy of Freefall (`--probe-permissions`) what macOS reports.
    /// A long-running process can keep an outdated answer after a switch is
    /// flipped in System Settings; a new process always reads the current one.
    static func freshStatus() async -> (accessibility: Bool, screen: Bool) {
        let fallback = (accessibility, screenRecording)
        guard let executable = Bundle.main.executablePath else { return fallback }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = ["--probe-permissions"]
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                guard (try? process.run()) != nil else {
                    continuation.resume(returning: fallback)
                    return
                }
                let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                guard output.contains("accessibility=") else {
                    continuation.resume(returning: fallback)
                    return
                }
                continuation.resume(returning: (output.contains("accessibility=true") || fallback.0,
                                                output.contains("screen=true") || fallback.1))
            }
        }
    }
}
