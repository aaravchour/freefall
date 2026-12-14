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
}
