import SwiftUI
import UIKit
import AVFoundation
import AVKit
import CoreMedia
import QuartzCore

// MARK: - Subtitle content (what the PiP card and the in-app preview both draw)

struct SubtitleContent: Equatable {
    var name: String = ""
    var ja: String = ""
    var zh: String = ""
    var idle: Bool = true
    var debugStatus: String? = nil      // shown in place of「——」while the self-test is running

    static let idleContent = SubtitleContent()
}

// MARK: - CoreGraphics card renderer -> CVPixelBuffer -> CMSampleBuffer (for the PiP video layer)

enum SubtitleRenderer {
    static let width = 720
    static let height = 360
    static let pillSize = CGSize(width: 720, height: 240)   // 3:1 for the small "banner" style

    /// Draws the dark rounded card with 名字 (yellow) / 日文 (light grey) / 中文 (white bold), auto-shrinking
    /// long text so it always fits. Mirrors the Android OverlayView layout.
    static func draw(_ content: SubtitleContent, in ctx: CGContext, size: CGSize) {
        let w = size.width, h = size.height
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        let path = UIBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), cornerRadius: 18)
        UIColor(red: 16 / 255.0, green: 16 / 255.0, blue: 20 / 255.0, alpha: 0.86).setFill()
        path.fill()
        UIColor(white: 1, alpha: 0.22).setStroke()
        path.lineWidth = 2
        path.stroke()

        if content.idle {
            let s = content.debugStatus ?? "——"
            let font = UIFont.systemFont(ofSize: content.debugStatus == nil ? 44 : 26, weight: .bold)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor(red: 208 / 255.0, green: 212 / 255.0, blue: 218 / 255.0, alpha: 1)]
            let ns = s as NSString
            let sz = ns.size(withAttributes: attrs)
            ns.draw(at: CGPoint(x: (w - sz.width) / 2, y: (h - sz.height) / 2), withAttributes: attrs)
            return
        }

        let padX: CGFloat = 26, padTop: CGFloat = 8, padBot: CGFloat = 8
        let maxW = w - padX * 2
        let tint = UIColor(red: 1, green: 1, blue: 1, alpha: 1)
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        centered.lineBreakMode = .byWordWrapping

        func mk(_ font: UIFont, _ color: UIColor) -> [NSAttributedString.Key: Any] {
            [.font: font, .foregroundColor: color, .paragraphStyle: centered]
        }
        let nameColor = UIColor(red: 255 / 255.0, green: 216 / 255.0, blue: 102 / 255.0, alpha: 1)
        let jaColor = UIColor(red: 223 / 255.0, green: 227 / 255.0, blue: 233 / 255.0, alpha: 1)

        var scale: CGFloat = 1.0
        var aName: [NSAttributedString.Key: Any] = [:], aJa: [NSAttributedString.Key: Any] = [:], aZh: [NSAttributedString.Key: Any] = [:]
        var rName = CGRect.zero, rJa = CGRect.zero, rZh = CGRect.zero
        for _ in 0..<12 {
            aName = mk(UIFont.systemFont(ofSize: 30 * scale, weight: .bold), nameColor)
            aJa = mk(UIFont.systemFont(ofSize: 24 * scale, weight: .regular), jaColor)
            aZh = mk(UIFont.systemFont(ofSize: 42 * scale, weight: .bold), tint)
            let opts: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
            let b1 = (content.name as NSString).boundingRect(with: CGSize(width: maxW, height: 9999), options: opts, attributes: aName, context: nil)
            let b2 = (content.ja as NSString).boundingRect(with: CGSize(width: maxW, height: 9999), options: opts, attributes: aJa, context: nil)
            let b3 = (content.zh as NSString).boundingRect(with: CGSize(width: maxW, height: 9999), options: opts, attributes: aZh, context: nil)
            rName = CGRect(x: padX, y: 0, width: maxW, height: ceil(b1.height))
            rJa = CGRect(x: padX, y: 0, width: maxW, height: ceil(b2.height))
            rZh = CGRect(x: padX, y: 0, width: maxW, height: ceil(b3.height))
            let total = rName.height + rJa.height + rZh.height + 4 + 4
            if total <= h - padTop - padBot || scale <= 0.5 { break }
            scale -= 0.06
        }
        let total = rName.height + rJa.height + rZh.height + 8
        var y = padTop + max(0, (h - padTop - padBot - total) * 0.30)
        let opts: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        rName.origin.y = y
        (content.name as NSString).draw(with: rName, options: opts, attributes: aName, context: nil)
        y += rName.height + 4
        rJa.origin.y = y
        (content.ja as NSString).draw(with: rJa, options: opts, attributes: aJa, context: nil)
        y += rJa.height + 4
        rZh.origin.y = y
        (content.zh as NSString).draw(with: rZh, options: opts, attributes: aZh, context: nil)
    }

    static func makeSampleBuffer(for content: SubtitleContent, size: CGSize) -> CMSampleBuffer? {
        let w = Int(size.width), h = Int(size.height)
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()
        ]
        var pb: CVPixelBuffer?
        let st = CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
        guard st == kCVReturnSuccess, let pixelBuffer = pb else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        guard let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        // UIKit drawing is top-left origin; flip the CG context.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(ctx)
        draw(content, in: ctx, size: size)
        UIGraphicsPopContext()

        var fd: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescriptionOut: &fd)
        guard let desc = fd else { return nil }
        let now = CMTime(seconds: CACurrentMediaTime(), preferredTimescale: 60)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 60), presentationTimeStamp: now, decodeTimeStamp: now)
        var sb: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescription: desc,
                                                 sampleTiming: &timing, sampleBufferOut: &sb)
        guard let buf = sb else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(buf, createIfNecessary: true), CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return buf
    }

    static func makeUIImage(for content: SubtitleContent, size: CGSize = CGSize(width: 720, height: 360)) -> UIImage? {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        let r = UIGraphicsImageRenderer(size: size, format: f)
        return r.image { rc in
            draw(content, in: rc.cgContext, size: size)
        }
    }
}

// MARK: - UIView backed by AVSampleBufferDisplayLayer (the PiP source layer lives in the app's window)

final class SampleBufferHostView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
}

struct PiPPreviewView: UIViewRepresentable {
    let hostView: SampleBufferHostView
    let content: SubtitleContent
    func makeUIView(context: Context) -> SampleBufferHostView { hostView }
    func updateUIView(_ uiView: SampleBufferHostView, context: Context) {}
}

// MARK: - PiP manager (system floating window that can sit over the game)

@available(iOS 27.0, *)
final class PiPManager: NSObject, ObservableObject, @unchecked Sendable {
    @Published var isPiPActive = false
    @Published var isPiPPossible = false
    @Published var statusText = "画中画未启动"
    @Published var useBanner = false     // false: 720x360 card, true: 720x240 banner (PiP ignores aspect changes live; restart PiP to apply)

    let hostView = SampleBufferHostView()
    private var controller: AVPictureInPictureController?
    private var possibleObs: NSKeyValueObservation?
    private var keepAlive: Timer?
    private var content = SubtitleContent.idleContent
    private var silentPlayer: AVAudioPlayer?
    private var attached = false

    private var currentSize: CGSize { useBanner ? SubtitleRenderer.pillSize : CGSize(width: SubtitleRenderer.width, height: SubtitleRenderer.height) }

    /// Configures the audio session and creates the PiP controller once the host view is in a window.
    func attachIfNeeded() {
        if Thread.isMainThread { MainActor.assumeIsolated { self.attachOnMain() } }
        else { DispatchQueue.main.async { [weak self] in self?.attachOnMain() } }
    }

    private func attachOnMain() {
        configureAudioSession()
        guard hostView.window != nil else { return }
        enqueueFrame(content)
        if attached, controller != nil { return }
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            statusText = "此设备不支持画中画"
            return
        }
        attached = true
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: hostView.displayLayer, playbackDelegate: self)
        let c = AVPictureInPictureController(contentSource: source)
        c.delegate = self
        c.canStartPictureInPictureAutomaticallyFromInline = true
        controller = c
        possibleObs?.invalidate()
        possibleObs = c.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] ctrl, _ in
            let p = ctrl.isPictureInPicturePossible
            DispatchQueue.main.async {
                guard let self else { return }
                self.isPiPPossible = p
                if !self.isPiPActive {
                    self.statusText = p ? "画中画已就绪：点「显示画中画」或直接切到游戏即会浮出" : "画中画准备中…（需要先有画面，且 App 在前台）"
                }
            }
        }
        startKeepAliveTimer()
    }

    private func configureAudioSession() {
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            try s.setActive(true)
        } catch {
            statusText = "音频会话异常: \(error.localizedDescription)"
        }
    }

    func startPiP() {
        if !Thread.isMainThread { DispatchQueue.main.async { [weak self] in self?.startPiP() }; return }
        MainActor.assumeIsolated { startPiPOnMain() }
    }

    private func startPiPOnMain() {
        attachOnMain()
        guard let c = controller else { statusText = "画中画控制器尚未就绪，请稍等 1 秒"; return }
        if c.isPictureInPictureActive { return }
        enqueueFrame(content)
        if c.isPictureInPicturePossible {
            DispatchQueue.main.async { c.startPictureInPicture() }
        } else {
            statusText = "正在等待系统允许画中画…"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self, let c = self.controller, !c.isPictureInPictureActive else { return }
                self.enqueueFrame(self.content)
                c.invalidatePlaybackState()
                if c.isPictureInPicturePossible { c.startPictureInPicture() }
                else { self.statusText = "画中画暂未就绪（supported=\(AVPictureInPictureController.isPictureInPictureSupported())，window=\(self.hostView.window != nil)）" }
            }
        }
    }

    func stopPiP() {
        if Thread.isMainThread { MainActor.assumeIsolated { stopPiPOnMain() } }
        else { DispatchQueue.main.async { [weak self] in self?.stopPiP() } }
    }

    private func stopPiPOnMain() {
        controller?.stopPictureInPicture()
        statusText = "画中画已关闭"
    }

    /// Shows new content on the PiP card (and the in-app preview layer).
    func show(_ c: SubtitleContent) {
        content = c
        DispatchQueue.main.async { [weak self] in self?.enqueueFrame(c) }
    }

    private func enqueueFrame(_ c: SubtitleContent) {
        let renderer = hostView.displayLayer.sampleBufferRenderer
        if renderer.status == .failed { renderer.flush() }
        guard let sb = SubtitleRenderer.makeSampleBuffer(for: c, size: currentSize) else { return }
        renderer.enqueue(sb)
    }

    private func startKeepAliveTimer() {
        keepAlive?.invalidate()
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.hostView.window != nil { self.enqueueFrame(self.content) }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        keepAlive = t
    }

    /// Restart PiP so a changed card size takes effect.
    func applySizeChange() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated {
                if self.controller?.isPictureInPictureActive == true {
                    self.controller?.stopPictureInPicture()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                        guard let self else { return }
                        self.enqueueFrame(self.content)
                        self.startPiP()
                    }
                } else {
                    self.enqueueFrame(self.content)
                }
            }
        }
    }
}

@available(iOS 27.0, *)
extension PiPManager: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) {
        DispatchQueue.main.async { [weak self] in
            self?.isPiPActive = true
            self?.statusText = "画中画已浮出：切到游戏即可看到字幕"
        }
    }
    func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
        DispatchQueue.main.async { [weak self] in
            self?.isPiPActive = false
            self?.statusText = "画中画已关闭"
        }
    }
    func pictureInPictureController(_ c: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            self?.statusText = "画中画启动失败: \(error.localizedDescription)"
        }
    }
    func pictureInPictureControllerWillStartPictureInPicture(_ c: AVPictureInPictureController) {}
    func pictureInPictureControllerWillStopPictureInPicture(_ c: AVPictureInPictureController) {}
    func pictureInPictureController(_ c: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        completionHandler(true)
    }
}

@available(iOS 27.0, *)
extension PiPManager: AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(_ c: AVPictureInPictureController, setPlaying playing: Bool) {}
    func pictureInPictureControllerTimeRangeForPlayback(_ c: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: CMTime(value: 3600 * 24, timescale: 1))
    }
    func pictureInPictureControllerIsPlaybackPaused(_ c: AVPictureInPictureController) -> Bool { false }
    func pictureInPictureController(_ c: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.enqueueFrame(self.content)
        }
    }
    func pictureInPictureController(_ c: AVPictureInPictureController, skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }
}
