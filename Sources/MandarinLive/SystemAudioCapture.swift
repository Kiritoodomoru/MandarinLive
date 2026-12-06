import Foundation
import AVFoundation
import CoreMedia
import ScreenCaptureKit

/// Captures macOS system audio (all desktop audio or a specific app) using ScreenCaptureKit,
/// without requiring microphone access or virtual audio drivers like BlackHole.
final class SystemAudioCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private let audioQueue = DispatchQueue(label: "com.mandarinlive.systemaudio", qos: .userInteractive)

    var onAudioBuffer: ((AVAudioPCMBuffer) -> Void)?
    var onAudioLevel: ((Float) -> Void)?
    var onError: ((Error) -> Void)?
    var onStopped: (() -> Void)?

    private var lastLevelDispatch: TimeInterval = 0

    /// Fetch available audio-capable running applications for the source picker.
    static func fetchAvailableApps() async throws -> [AudioSourceApp] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let ownBundleID = Bundle.main.bundleIdentifier
        let apps = content.applications
            .filter { app in
                !app.applicationName.isEmpty &&
                app.bundleIdentifier != ownBundleID
            }
            .map { app in
                AudioSourceApp(
                    id: "\(app.processID)-\(app.bundleIdentifier)",
                    pid: app.processID,
                    name: app.applicationName,
                    bundleIdentifier: app.bundleIdentifier
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        // Deduplicate by name while keeping first PID
        var seen = Set<String>()
        let uniqueApps = apps.filter { app in
            if seen.contains(app.name) { return false }
            seen.insert(app.name)
            return true
        }
        return [.allSystemAudio] + uniqueApps
    }

    /// Start capturing system audio for the selected source.
    func start(source: AudioSourceApp) async throws {
        await stop()

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else {
            throw CaptureError.noDisplayFound
        }

        let filter: SCContentFilter
        if let targetPID = source.pid,
           let targetApp = content.applications.first(where: { $0.processID == targetPID }) {
            // Capture audio exclusively from the chosen app
            filter = SCContentFilter(
                display: display,
                including: [targetApp],
                exceptingWindows: []
            )
        } else {
            // Capture all system audio (excluding our own app)
            let excludedApps = content.applications.filter {
                $0.bundleIdentifier == Bundle.main.bundleIdentifier
            }
            filter = SCContentFilter(
                display: display,
                excludingApplications: excludedApps,
                exceptingWindows: []
            )
        }

        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48000
        config.channelCount = 2

        // Minimize video overhead since we only need audio
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.showsCursor = false

        let newStream = SCStream(filter: filter, configuration: config, delegate: self)
        try newStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        try await newStream.startCapture()
        self.stream = newStream
    }

    func stop() async {
        guard let activeStream = stream else { return }
        stream = nil
        do {
            try await activeStream.stopCapture()
        } catch {
            // Stream may already have stopped
        }
        onAudioLevel?(0)
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        guard CMSampleBufferDataIsReady(sampleBuffer) else { return }

        guard let pcmBuffer = makePCMBuffer(from: sampleBuffer) else { return }

        // Compute normalized RMS level at ~20Hz for UI meter
        let now = CFAbsoluteTimeGetCurrent()
        if now - lastLevelDispatch > 0.05 {
            lastLevelDispatch = now
            let level = computeLevel(from: pcmBuffer)
            onAudioLevel?(level)
        }

        onAudioBuffer?(pcmBuffer)
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        self.stream = nil
        onAudioLevel?(0)
        onError?(error)
        onStopped?()
    }

    // MARK: - PCM Conversion

    private func makePCMBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return nil
        }

        var asbd = asbdPtr.pointee
        guard let audioFormat = AVAudioFormat(streamDescription: &asbd) else {
            return nil
        }

        let numSamples = CMSampleBufferGetNumSamples(sampleBuffer)
        guard numSamples > 0 else { return nil }

        guard let pcmBuffer = AVAudioPCMBuffer(
            pcmFormat: audioFormat,
            frameCapacity: AVAudioFrameCount(numSamples)
        ) else {
            return nil
        }
        pcmBuffer.frameLength = AVAudioFrameCount(numSamples)

        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(numSamples),
            into: pcmBuffer.mutableAudioBufferList
        )

        guard status == noErr else { return nil }
        return pcmBuffer
    }

    private func computeLevel(from buffer: AVAudioPCMBuffer) -> Float {
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0, let channelData = buffer.floatChannelData?[0] else {
            return 0
        }
        var sumSquares: Float = 0
        let stride = max(1, frameLength / 256)
        var count = 0
        var i = 0
        while i < frameLength {
            let sample = channelData[i]
            sumSquares += sample * sample
            count += 1
            i += stride
        }
        guard count > 0 else { return 0 }
        let rms = sqrt(sumSquares / Float(count))
        // Convert to a pleasant 0...1 visual meter curve
        let db = 20 * log10(max(rms, 1e-6))
        let normalized = max(0, min(1, (db + 55) / 50))
        return normalized
    }

    enum CaptureError: LocalizedError {
        case noDisplayFound

        var errorDescription: String? {
            switch self {
            case .noDisplayFound:
                return "No active display was found to attach system audio capture."
            }
        }
    }
}
