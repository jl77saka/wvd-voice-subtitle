import SwiftUI
import AVKit
import UIKit

@main
struct WVDSubtitleApp: App {
    @StateObject private var model = AppModel()
    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
        }
    }
}

@available(iOS 27.0, *)
struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var pip = PiPManager()
    @State private var banner = false
    @State private var timer: Timer?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("WVD 实时字幕 · iOS 验证版").font(.title2).bold().foregroundColor(Color(red: 1, green: 0.85, blue: 0.4))
                Text("v0.1 · iOS 27+ 验证版 · ScreenCaptureKit 系统混音捕获 + 指纹匹配 + 画中画字幕")
                    .font(.caption).foregroundColor(.secondary)

                // ---------- capture ----------
                section("1. 捕获（系统混音）")
                statusRow("状态", AppModel.describe(model.captureState))
                HStack {
                    Button(model.captureState == .capturing ? "捕获中…" : "开始捕获（全屏）") { model.startCapture() }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.captureState == .capturing || model.captureState == .starting || model.captureState == .waitingForPicker)
                    Button("停止") { model.stopCapture() }
                        .buttonStyle(.bordered)
                }
                Text("点「开始捕获」→ 在系统弹窗里选「整个屏幕」→ 暂不离开本页 → 点「显示画中画」→ 再切到游戏。")
                    .font(.footnote).foregroundColor(.secondary)

                // ---------- metrics ----------
                section("2. 音频流（实时）")
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                    GridRow { metric("缓冲数", "\(model.buffers)  (\(String(format: "%.1f", model.chunksPerSec))/s)"); metric("采样率", model.sampleRate > 0 ? "\(model.sampleRate) Hz" : "—") }
                    GridRow { metric("声道", model.channels > 0 ? "\(model.channels)" : "—"); metric("累计流时长", String(format: "%.1f s", model.streamSeconds)) }
                    GridRow { metric("RMS", String(format: "%.4f", model.lastRMS)); metric("峰值", String(format: "%.4f", model.lastPeak)) }
                    GridRow { metric("最大间隔", String(format: "%.3f s", model.maxGapS)); metric("最后缓冲", model.lastBufferAt.map { String(format: "%.1f s 前", Date().timeIntervalSince($0)) } ?? "—") }
                }
                .font(.system(.footnote, design: .monospaced))

                // ---------- matcher ----------
                section("3. 识别")
                statusRow("索引", model.indexInfo)
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                    GridRow { metric("分析步数", "\(model.stepCount)"); metric("命中次数", "\(model.hits)") }
                    GridRow { metric("步长", "\(model.stepMs) ms"); metric("匹配耗时", String(format: "%.0f ms (均 %.0f)", model.lastMatchMs, model.avgMatchMs)) }
                }
                .font(.system(.footnote, design: .monospaced))
                Text("最近命中: " + model.lastHitText).font(.footnote)
                HStack {
                    Button("自检（离线，不需要捕获）") { model.runSelfTest() }
                        .buttonStyle(.bordered)
                        .disabled(model.selftestRunning || !model.indexReady)
                    Button("测试：显示一条字幕") { model.debugShow(cue: "700901011", name: nil, ja: nil, zh: nil) }
                        .buttonStyle(.bordered)
                }
                if !model.selftestResult.isEmpty {
                    Text(model.selftestResult).font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(6)
                        .background(Color.black.opacity(0.25))
                        .cornerRadius(6)
                }

                // ---------- WAV record ----------
                section("4. 录制（WAV，供离线核对）")
                HStack {
                    Button(model.recording ? "停止录制（\(String(format: "%.1f", model.recordedSeconds)) s）" : "开始录制") { model.toggleRecording() }
                        .buttonStyle(.bordered)
                        .disabled(model.captureState != .capturing)
                    if let u = model.recordURL {
                        ShareLink(item: u) { Text("分享上次 WAV") }.buttonStyle(.bordered)
                    }
                }
                Text(model.recordURL.map { "文件: \($0.lastPathComponent)（Documents，开始录制前 3 秒也会录进去）" } ?? "开始录制前的 3 秒音频会作为预录一起保存；录制/自检的 WAV 回到电脑上可直接用 PC 版索引核对。")
                    .font(.footnote).foregroundColor(.secondary)

                // ---------- PiP ----------
                section("5. 画中画字幕（浮在游戏上）")
                Text(pip.statusText).font(.footnote)
                HStack {
                    Button(pip.isPiPActive ? "关闭画中画" : "显示画中画") {
                        if pip.isPiPActive { pip.stopPiP() } else { pip.startPiP() }
                    }.buttonStyle(.bordered)
                        .disabled(!AppModel.pipSupported)
                    Toggle("横幅样式（3:1）", isOn: $banner).onChange(of: banner) { _, v in model.setBanner(v) }
                        .fixedSize()
                }
                Text("画中画是系统小窗，出现在屏幕角落，可拖动；它是视频卡片，不能透明或居中。")
                    .font(.footnote).foregroundColor(.secondary)

                // ---------- preview (also the PiP source layer) ----------
                section("6. 字幕卡片预览（也是画中画的源画面）")
                PiPPreviewView(hostView: pip.hostView, content: model.current)
                    .frame(height: 180)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .onAppear { model.attachPiP(pip) }
                    .onChange(of: pip.hostView.window != nil) { _, hasWin in
                        if hasWin { DispatchQueue.main.async { pip.attachIfNeeded() } }
                    }

                // ---------- logs ----------
                section("7. 日志")
                Text(model.logs.suffix(40).joined(separator: "\n"))
                    .font(.system(.caption2, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                    .background(Color.black.opacity(0.25))
                    .cornerRadius(6)
            }
            .padding(16)
        }
        .background(Color(red: 0.078, green: 0.086, blue: 0.102).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear {
            model.attachPiP(pip)
            DispatchQueue.main.async { pip.attachIfNeeded() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { pip.attachIfNeeded() }
            if timer == nil {
                timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
                    DispatchQueue.main.async { model.tick() }
                }
                RunLoop.main.add(timer!, forMode: .common)
            }
            let env = ProcessInfo.processInfo.environment
            if let cue = env["WVD_DEBUG_CUE"], !cue.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { model.debugShow(cue: cue, name: nil, ja: nil, zh: nil) }
            }
            if env["WVD_SELFTEST"] == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { model.runSelfTest() }
            }
        }
    }

    @ViewBuilder private func section(_ t: String) -> some View {
        Text(t).font(.headline).foregroundColor(Color(red: 1, green: 0.85, blue: 0.4)).padding(.top, 6)
    }
    @ViewBuilder private func statusRow(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top) { Text(k).font(.footnote).foregroundColor(.secondary).frame(width: 44, alignment: .leading); Text(v).font(.footnote) }
    }
    @ViewBuilder private func metric(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(k).font(.caption2).foregroundColor(.secondary)
            Text(v).font(.system(.footnote, design: .monospaced))
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

@available(iOS 27.0, *)
extension AppModel {
    static var pipSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }
}
