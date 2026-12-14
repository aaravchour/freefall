import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import Speech

enum Permissions {
    static func requestAll() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if !CGPreflightScreenCaptureAccess() {
            _ = CGRequestScreenCaptureAccess()
        }
        AVCaptureDevice.requestAccess(for: .audio) { _ in }
        SFSpeechRecognizer.requestAuthorization { _ in }
    }

    static var accessibility: Bool { AXIsProcessTrusted() }
    static var screenRecording: Bool { CGPreflightScreenCaptureAccess() }
    static var microphone: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }
    static var speech: Bool { SFSpeechRecognizer.authorizationStatus() == .authorized }

    static var summary: String {
        func mark(_ ok: Bool) -> String { ok ? "✓" : "✗" }
        return "Accessibility \(mark(accessibility))  Screen \(mark(screenRecording))  Mic \(mark(microphone))  Speech \(mark(speech))"
    }

    static var allGranted: Bool { accessibility && screenRecording && microphone && speech }

    static func openSettings() {
        let pane = !accessibility ? "Privacy_Accessibility"
            : !screenRecording ? "Privacy_ScreenCapture"
            : !microphone ? "Privacy_Microphone"
            : "Privacy_SpeechRecognition"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}
