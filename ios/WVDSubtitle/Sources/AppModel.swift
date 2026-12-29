import Foundation
import SwiftUI
import AVFoundation
import UIKit

/// Owns the capture manager, the matcher engine and the PiP card. All UI-visible state is @Published on the main thread.
@available(iOS 27.0, *)
final class AppModel: ObservableObject {
    // ---- capture status ----
    @Published var captureState: CaptureManager.State = .idle
    @Published var buffers = 0
    @Published var lastRMS: Double = 0          // linear
    @Published var lastPeak: Double = 0
    @Published var sampleRate: Int = 0
    @Published var channels: Int = 0
    @Published var lastBufferAt: Date? = nil
    @Published var maxGapS: Double = 0
    @Published var streamSeconds: Double = 0
    @Published var chunksPerSec: Double = 0

    // ---- matcher / subtitles ----
    @Published var indexReady = false
    @Published var indexInfo = "未加载"
    @Published var stepCount = 0
    @Published var hits = 0
    @Published var stepMs: Int = 250
    @Published var lastMatchMs: Double = 0
    @Published var lastHitText: String = "（还没有命中）"
    @Published var current: SubtitleContent = .idleContent

    // ---- recording (WAV export of captured audio) ----
    @Published var recording = false
    @Published var recordedSeconds: Double = 0
    @Published var recordURL: URL? = nil

    // ---- logs ----
    @Published var logs: [String] = []

    // ---- self test (offline matcher parity with the PC/Android build) ----
    @Published var selftestRunning = false
    @Published var selftestResult = ""

    // ---- PiP ----
    var pip: PiPManager?

    let capture = CaptureManager()
    private var engine: Engine?
    private let engineQueue = DispatchQueue(label: "com.wvd.subtitle.engine", qos: .userInitiated)
    private let preRollMax = CaptureManager.sampleRate * Int(CaptureManager.preRollSeconds)
    // state touched only on engineQueue
    private var preRoll: [Float] = []                 // samples before the WAV record start (up to preRollSeconds)
    private var recWriter: WAVWriter?
    private var recSamples = 0
    private var recStartedAt = Date()
    private var hideWork: DispatchWorkItem?
    private var chunkTimes: [Date] = []
    private var lastStatsAt = Date()
    private var chunksSinceStats = 0

    // MARK: - setup

    init() {
        capture.onState = { [weak self] s in
            guard let self else { return }
            self.captureState = s
            self.log("捕获状态: \(AppModel.describe(s))")
        }
        capture.onChunk = { [weak self] c in self?.onAudioChunk(c) }
        loadIndex()
    }

    static func describe(_ s: CaptureManager.State) -> String {
        switch s {
        case .idle: return "空闲"
        case .waitingForPicker: return "等待系统选择屏幕（请选「整个屏幕」）"
        case .starting: return "启动中…"
        case .capturing: return "捕获中"
        case .failed(let m): return "失败: \(m)"
        }
    }

    func log(_ s: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        let line = "\(f.string(from: Date()))  \(s)"
        if Thread.isMainThread {
            appendLog(line)
        } else {
            DispatchQueue.main.async { [weak self] in self?.appendLog(line) }
        }
    }

    private func appendLog(_ line: String) {
        logs.append(line)
        if logs.count > 300 { logs.removeFirst(logs.count - 300) }
    }

    // MARK: - bundled data location (WVDData, not "Resources": an iOS app bundle cannot contain a custom folder named Resources)

    /// URL of the bundled WVDData directory (`.app/WVDData`), or nil when missing.
    static func wvdDataURL() -> URL? {
        let fm = FileManager.default
        let dataURL = Bundle.main.bundleURL.appendingPathComponent("WVDData", isDirectory: true)
        if fm.fileExists(atPath: dataURL.path) { return dataURL }
        // fallback: some build layouts keep the folder-reference subdirectories at the bundle root
        return Bundle.main.resourceURL
    }

    static func wvdSubdirURL(_ name: String) -> URL? {
        let fm = FileManager.default
        let direct = Bundle.main.bundleURL.appendingPathComponent("WVDData", isDirectory: true).appendingPathComponent(name, isDirectory: true)
        if fm.fileExists(atPath: direct.path) { return direct }
        let flat = Bundle.main.bundleURL.appendingPathComponent(name, isDirectory: true)
        if fm.fileExists(atPath: flat.path) { return flat }
        return nil
    }

    // MARK: - index loading

    private func loadIndex() {
        let t0 = Date()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                let dataPath = Bundle.main.bundleURL.appendingPathComponent("WVDData", isDirectory: true).path
                let fm = FileManager.default
                self.log("数据目录: \(dataPath) (存在: \(fm.fileExists(atPath: dataPath)))")
                guard let dir = AppModel.wvdSubdirURL("Index") else {
                    throw NSError(domain: "WVD", code: 1, userInfo: [NSLocalizedDescriptionKey: "找不到 WVDData/Index 资源目录（bundle: \(Bundle.main.bundlePath)）"])
                }
                self.log("加载索引: \(dir.path)")
                let m = try Matcher.load(directory: dir)
                let e = Engine(matcher: m)
                let dt = Date().timeIntervalSince(t0)
                self.engineQueue.async {
                    self.engine = e
                }
                DispatchQueue.main.async {
                    self.indexReady = true
                    self.indexInfo = "已加载 \(m.cues.count) 条台词 / \(m.nHashes) hashes / \(m.nEntries) postings（\(String(format: "%.1f", dt)) s）"
                    self.log("索引就绪: " + self.indexInfo)
                }
            } catch {
                DispatchQueue.main.async {
                    self.indexInfo = "索引加载失败: \(error.localizedDescription)"
                    self.log("索引加载失败: \(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - controls

    func startCapture() {
        DispatchQueue.main.async { [weak self] in self?.capture.startCapture() }
    }

    func stopCapture() {
        stopRecording()
        capture.stopCapture()
        hideWork?.cancel()
        setCurrent(.idleContent)
    }

    func toggleRecording() {
        if recording { stopRecording() } else { startRecording() }
    }

    private func startRecording() {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = docs.appendingPathComponent("wvd_capture_\(f.string(from: Date())).wav")
        guard let w = WAVWriter(url: url, sampleRate: CaptureManager.sampleRate) else {
            log("无法创建 WAV 文件: \(url.path)")
            return
        }
        recording = true
        recStartedAt = Date()
        recordURL = url
        recordedSeconds = 0
        engineQueue.async { [weak self] in
            guard let self else { return }
            self.recWriter = w
            // dump the pre-roll (up to 3 s of audio captured before the tap) first
            if !self.preRoll.isEmpty { w.append(self.preRoll) }
            self.recSamples = self.preRoll.count
            self.preRoll.removeAll(keepingCapacity: true)
        }
        log("开始录制: \(url.lastPathComponent)")
    }

    private func stopRecording() {
        guard recording else { return }
        recording = false
        let secs = recordedSeconds
        let name = recordURL?.lastPathComponent ?? "?"
        engineQueue.async { [weak self] in
            guard let self else { return }
            let w = self.recWriter
            self.recWriter = nil
            w?.close()
            DispatchQueue.main.async { [weak self] in
                self?.log("录制已保存: \(name)（\(String(format: "%.1f", secs)) s）")
            }
        }
    }

    // MARK: - audio path

    private func onAudioChunk(_ c: AudioChunk) {
        buffers += 1
        lastRMS = c.rms
        lastPeak = c.peak
        sampleRate = Int(c.sampleRate)
        channels = c.channels
        lastBufferAt = Date()
        if c.gap > maxGapS { maxGapS = c.gap }
        streamSeconds += Double(c.frames) / max(1.0, c.sampleRate)
        if recording { recordedSeconds = Date().timeIntervalSince(recStartedAt) }
        chunksSinceStats += 1
        chunkTimes.append(Date())
        if chunkTimes.count > 64 { chunkTimes.removeFirst() }
        if Date().timeIntervalSince(lastStatsAt) >= 1.0 {
            let dt = Date().timeIntervalSince(lastStatsAt)
            chunksPerSec = Double(chunksSinceStats) / dt
            chunksSinceStats = 0
            lastStatsAt = Date()
        }

        // hand samples to the engine queue (value copy; AudioChunk is Sendable)
        engineQueue.async { [weak self] in
            guard let self else { return }
            if let w = self.recWriter {
                w.append(c.samples)
                self.recSamples += c.samples.count
            } else {
                self.preRoll.append(contentsOf: c.samples)
                if self.preRoll.count > self.preRollMax {
                    self.preRoll.removeFirst(self.preRoll.count - self.preRollMax)
                }
            }
            if let e = self.engine {
                e.write(c.samples)
            }
        }
    }

    /// Called by the UI every 50 ms: runs one analysis step when the adaptive interval has elapsed.
    private var lastStepWall = Date()
    func tick() {
        let nowMs = Date().timeIntervalSince(lastStepWall) * 1000
        let step = stepMs
        guard nowMs >= Double(step) else { return }
        lastStepWall = Date()
        engineQueue.async { [weak self] in
            guard let self, let e = self.engine else { return }
            let now = Date().timeIntervalSince1970
            let hit = e.step(now: now)
            let mm = e.lastMatchMs
            let newStep: Int
            if mm > 180 { newStep = min(600, e.stepMs + 40) }
            else if mm >= 0 && mm < 100 && e.stepMs > 250 { newStep = max(250, e.stepMs - 20) }
            else { newStep = e.stepMs }
            e.stepMs = newStep
            DispatchQueue.main.async {
                self.stepCount += 1
                self.stepMs = newStep
                if mm >= 0 {
                    self.lastMatchMs = mm
                    self.tickCounted += 1
                    self.tickMsTotal += mm
                }
                if let hit {
                    self.hits += 1
                    let votesText = hit.votes > 0 ? "\(hit.votes) votes" : "accumulated"
                    self.lastHitText = "\(hit.name) \(hit.cue)（\(votesText)）\n\(hit.ja)\n\(hit.zh)"
                    self.log("[HIT] \(hit.name) / \(hit.cue) (\(votesText)) \(hit.ja) | \(hit.zh)")
                    self.showSubtitle(SubtitleContent(name: hit.name, ja: hit.ja, zh: hit.zh, idle: false, debugStatus: nil), durationMs: hit.durationMs)
                }
            }
        }
    }
    private var tickCounted = 0
    private var tickMsTotal = 0.0
    var avgMatchMs: Double { tickCounted > 0 ? tickMsTotal / Double(tickCounted) : 0 }

    private func showSubtitle(_ c: SubtitleContent, durationMs: Int) {
        hideWork?.cancel()
        setCurrent(c)
        let work = DispatchWorkItem { [weak self] in self?.setCurrent(.idleContent) }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(durationMs), execute: work)
    }

    private func setCurrent(_ c: SubtitleContent) {
        current = c
        pip?.show(c)
    }

    /// Debug / self-test hook: show a cue (or arbitrary text) as if it had been recognised.
    func debugShow(cue: String?, name: String?, ja: String?, zh: String?) {
        if let cue, let e = engineOnMain() {
            let m = e.matcher
            if let idx = m.indexOfCue(cue) {
                let c = SubtitleContent(name: m.names[idx], ja: m.jas[idx], zh: m.zhs[idx], idle: false, debugStatus: nil)
                showSubtitle(c, durationMs: 3500)
                log("[DEBUG] 显示 \(cue): \(m.names[idx])")
                return
            }
        }
        let c = SubtitleContent(name: name ?? "", ja: ja ?? "", zh: zh ?? "", idle: false, debugStatus: nil)
        showSubtitle(c, durationMs: 3500)
    }

    private func engineOnMain() -> Engine? {
        var e: Engine?
        engineQueue.sync { e = self.engine }
        return e
    }

    // MARK: - offline self-test (no capture needed; runs in the Simulator and on device)

    /// Loads the bundled 2.2 s test window (a real 凛音 line), runs the matcher and compares the query hashes with the
    /// reference file produced by the Android/Java build (must be bit-identical), then checks the top candidate.
    func runSelfTest() {
        guard !selftestRunning else { return }
        selftestRunning = true
        selftestResult = "running…"
        setCurrent(SubtitleContent(idle: true, debugStatus: "自检中…"))
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var lines: [String] = []
            var ok = true
            do {
                let dataURL = Bundle.main.bundleURL.appendingPathComponent("WVDData", isDirectory: true)
                let fm = FileManager.default
                lines.append("data dir: \(dataURL.path) exists=\(fm.fileExists(atPath: dataURL.path))")
                guard let dir = AppModel.wvdSubdirURL("Index"),
                      let stDir = AppModel.wvdSubdirURL("SelfTest") else {
                    throw NSError(domain: "WVD", code: 2, userInfo: [NSLocalizedDescriptionKey: "缺少 WVDData/Index 或 WVDData/SelfTest 资源（bundle: \(Bundle.main.bundlePath)）"])
                }
                lines.append("index dir: \(dir.path)")
                lines.append("selftest dir: \(stDir.path)")
                let t0 = Date()
                let m = try Matcher.load(directory: dir)
                lines.append("index: \(m.cues.count) clips, \(m.nHashes) hashes, \(m.nEntries) postings, load \(String(format: "%.2f", Date().timeIntervalSince(t0))) s")

                let winData = try Data(contentsOf: stDir.appendingPathComponent("selftest_window.bin"))
                let win: [Float] = Matcher.loadArray(winData, Float.self)
                lines.append("window: \(win.count) samples (\(String(format: "%.2f", Double(win.count) / 48000.0)) s)")

                let refData = try Data(contentsOf: stDir.appendingPathComponent("ref_query_hashes.bin"))
                let ref: [Int32] = Matcher.loadArray(refData, Int32.self)
                let refN = Int(ref[0])

                let t1 = Date()
                let q = m.queryHashesCopy(win)
                let qMs = Date().timeIntervalSince(t1) * 1000
                var same = (q.n == refN)
                var firstDiff = -1
                if same {
                    for i in 0..<refN {
                        if q.h[i] != ref[1 + i * 2] || q.fr[i] != ref[2 + i * 2] { same = false; firstDiff = i; break }
                    }
                }
                lines.append("query hashes: \(q.n) (ref \(refN)) in \(String(format: "%.0f", qMs)) ms -> \(same ? "IDENTICAL to Android/PC reference ✓" : "MISMATCH at \(firstDiff) ✗")")
                if !same { ok = false }

                let t2 = Date()
                let r = m.match(win, win.count, 5)
                let mMs = Date().timeIntervalSince(t2) * 1000
                lines.append("match: \(String(format: "%.0f", mMs)) ms, nTotal=\(r.nTotal)")
                for c in r.cands.prefix(3) {
                    lines.append("  \(c.cue) votes=\(c.votes) off=\(c.offsetFrames) \(m.names[c.clipId]) | \(m.jas[c.clipId]) | \(m.zhs[c.clipId])")
                }
                if let top = r.cands.first {
                    if top.cue == "700901011" && top.votes == 743 && top.offsetFrames == 0 {
                        lines.append("top candidate: 700901011 votes=743 off=0 ✓ (matches Android/PC)")
                    } else {
                        lines.append("top candidate UNEXPECTED (expected 700901011 votes=743 off=0) ✗")
                        ok = false
                    }
                } else { lines.append("no candidate ✗"); ok = false }

                // Engine-level check: push the window through the ring buffer and run one step.
                let e = Engine(matcher: m)
                e.write(win)
                let hit = e.step(now: 100.0)
                if let h = hit, h.cue == "700901011", h.votes == 743 {
                    lines.append("engine step: hit \(h.name) \(h.cue) votes=\(h.votes) dur=\(h.durationMs) ms ✓")
                } else {
                    lines.append("engine step: \(hit == nil ? "no hit" : "hit \(hit!.cue) votes=\(hit!.votes)") ✗")
                    ok = false
                }
                lines.append("RESULT: \(ok ? "PASS ✓" : "FAIL ✗")")
            } catch {
                lines.append("ERROR: \(error.localizedDescription)")
                ok = false
            }
            let text = lines.joined(separator: "\n")
            DispatchQueue.main.async {
                self?.selftestRunning = false
                self?.selftestResult = text
                self?.log("自检完成: " + (text.contains("PASS") ? "PASS" : "FAIL"))
                if let self {
                    let first = text.contains("PASS")
                    // put the result on the PiP card / preview for 8 seconds so it can be screenshotted
                    let c = SubtitleContent(idle: true, debugStatus: first ? "自检 PASS ✓\nhashes 与安卓/PC 逐位一致\n700901011 votes=743" : "自检 FAIL ✗\n" + (lines.first(where: { $0.contains("✗") || $0.contains("ERROR") }) ?? ""))
                    self.setCurrent(c)
                    self.hideWork?.cancel()
                    let work = DispatchWorkItem { [weak self] in self?.setCurrent(.idleContent) }
                    self.hideWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 8.0, execute: work)
                }
            }
        }
    }

    // MARK: - PiP

    func attachPiP(_ manager: PiPManager) {
        if pip === manager { return }
        pip = manager
        manager.show(current)
    }

    func setBanner(_ banner: Bool) {
        guard let pip else { return }
        pip.useBanner = banner
        pip.applySizeChange()
    }
}
