import Foundation
import AVFoundation
import CoreMedia
import ScreenCaptureKit
import UIKit

/// Wraps an SCContentFilter so it can cross a Task boundary (the type isn't Sendable in the iOS 27 SDK).
private final class FilterBox: @unchecked Sendable {
    let value: SCContentFilter
    init(_ v: SCContentFilter) { value = v }
}

/// One captured audio chunk handed to the engine side (background queue). Sendable value type.
struct AudioChunk: Sendable {
    let samples: [Float]
    let sampleRate: Double
    let channels: Int
    let frames: Int
    let rms: Double
    let peak: Double
    let pts: Double
    let gap: Double
    let mono: Bool        // sample rate is not 48 kHz and a resample is needed (not expected with sampleRate=48000)
}

/// ScreenCaptureKit full-display capture: system content picker -> SCStream with audio only (no microphone).
/// iOS 27+ only. Must run on a physical device (ScreenCaptureKit is absent from the Simulator SDK).
@available(iOS 27.0, *)
final class CaptureManager: NSObject, @unchecked Sendable {
    static let sampleRate = 48_000
    static let windowSeconds = 2.2          // live matcher window
    static let preRollSeconds = 3.0         // extra audio kept for the WAV export ("before the tap")

    enum State: Equatable {
        case idle
        case waitingForPicker     // picker is on screen
        case starting
        case capturing
        case failed(String)
    }

    /// Called on the main queue.
    var onState: ((State) -> Void)?
    /// Called on the main queue for every audio buffer (value type, safe to hand over).
    var onChunk: ((AudioChunk) -> Void)?

    private let picker = SCContentSharingPicker.shared
    private var stream: SCStream?
    private let sampleQueue = DispatchQueue(label: "com.wvd.subtitle.screen-audio", qos: .userInitiated)
    private let stateLock = NSLock()
    private var stateValue: State = .idle
    private var lastPTS: Double?
    private var bufferCount = 0

    var state: State {
        get { stateLock.lock(); defer { stateLock.unlock() }; return stateValue }
        set { stateLock.lock(); stateValue = newValue; stateLock.unlock() }
    }

    override init() {
        super.init()
    }

    private func report(_ s: State) {
        state = s
        if Thread.isMainThread { onState?(s) } else { DispatchQueue.main.async { [weak self] in self?.onState?(s) } }
    }

    var isCapturing: Bool { stream != nil }

    // MARK: - Picker

    /// Shows the system content-sharing picker; the user picks "Entire Screen". The stream starts from the
    /// picker callback. Microphone is turned off in the picker configuration and never requested.
    @MainActor
    func startCapture() {
        guard SCContentSharingPicker.shared.isAvailable else {
            report(.failed("系统不支持屏幕共享选择器"))
            return
        }
        picker.remove(self)
        picker.add(self)
        var cfg = SCContentSharingPickerConfiguration()
        cfg.showsMicrophoneControl = false
        picker.defaultConfiguration = cfg
        picker.isActive = true
        report(.waitingForPicker)
        picker.present()
    }

    func stopCapture() {
        picker.isActive = false
        stateLock.lock()
        let s = stream
        stream = nil
        stateLock.unlock()
        if s != nil {
            Task { [weak self] in
                do { try await s?.stopCapture() } catch { self?.report(.failed("停止失败: \(error.localizedDescription)")) }
                self?.report(.idle)
            }
        } else {
            report(.idle)
        }
    }

    // MARK: - Stream

    @MainActor
    private func startStream(with filter: SCContentFilter) {
        stateLock.lock()
        let old = stream
        stream = nil
        stateLock.unlock()
        Task { [weak self] in
            do { try await old?.stopCapture() } catch {}
            guard let self else { return }
            self.report(.starting)
            let config = SCStreamConfiguration()
            config.capturesAudio = true
            config.sampleRate = CaptureManager.sampleRate
            config.channelCount = 1                      // mono (1) — what the matcher wants
            config.excludesCurrentProcessAudio = true    // don't let our own sounds in (best effort)
            let newStream = SCStream(filter: filter, configuration: config, delegate: self)
            do {
                try newStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: self.sampleQueue)
                try await newStream.startCapture()
                self.stateLock.lock()
                self.stream = newStream
                self.stateLock.unlock()
                self.report(.capturing)
            } catch {
                self.report(.failed("启动捕获失败: \(error.localizedDescription)"))
            }
        }
    }

    private func handleAudio(_ sampleBuffer: CMSampleBuffer) {
        guard sampleBuffer.isValid, let parsed = AudioIO.parseMonoFloat(sampleBuffer: sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let ptsS = pts.isNumeric ? pts.seconds : 0
        let dur = CMSampleBufferGetDuration(sampleBuffer)
        var gap = 0.0
        stateLock.lock()
        if let lp = lastPTS, ptsS > 0 { gap = ptsS - lp }
        if ptsS > 0 { lastPTS = ptsS }
        bufferCount += 1
        stateLock.unlock()
        let mono = abs(parsed.sampleRate - 48000.0) > 1.0
        let chunk = AudioChunk(samples: parsed.samples, sampleRate: parsed.sampleRate, channels: parsed.channels,
                               frames: parsed.frames, rms: parsed.rms, peak: parsed.peak, pts: ptsS, gap: gap, mono: mono)
        let cb = onChunk
        DispatchQueue.main.async { cb?(chunk) }
    }
}

@available(iOS 27.0, *)
extension CaptureManager: SCStreamOutput {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }   // only the audio output is registered; .screen / .microphone are never attached
        handleAudio(sampleBuffer)
    }
}

@available(iOS 27.0, *)
extension CaptureManager: SCStreamDelegate {
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        stateLock.lock()
        if self.stream === stream { self.stream = nil }
        stateLock.unlock()
        report(.failed("捕获被系统停止: \(error.localizedDescription)"))
    }
}

@available(iOS 27.0, *)
extension CaptureManager: SCContentSharingPickerObserver {
    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        // iOS has no updateContentFilter(); the picker calls with stream == nil for a new pick -> start a fresh stream.
        let box = FilterBox(filter)
        DispatchQueue.main.async { [weak self] in
            self?.startStream(with: box.value)
        }
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.stream == nil { self.report(.idle) }
        }
    }

    func contentSharingPickerStartDidFailWithError(_ error: Error) {
        DispatchQueue.main.async { [weak self] in
            self?.report(.failed("选择器错误: \(error.localizedDescription)"))
        }
    }
}
