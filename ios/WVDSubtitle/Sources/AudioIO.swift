import Foundation
import AVFoundation
import CoreMedia

/// Converts ScreenCaptureKit `.audio` CMSampleBuffers (Float32 / Int16, interleaved or planar) into mono Float32
/// at the stream's sample rate, plus RMS / peak for the metrics display.
enum AudioIO {
    struct Parsed {
        let samples: [Float]
        let sampleRate: Double
        let channels: Int
        let frames: Int
        let rms: Double
        let peak: Double
    }

    static func parseMonoFloat(sampleBuffer: CMSampleBuffer) -> Parsed? {
        guard let fd = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(fd) else { return nil }
        let asbd = asbdPtr.pointee
        let n = CMSampleBufferGetNumSamples(sampleBuffer)
        guard n > 0 else { return nil }
        let ch = max(1, Int(asbd.mChannelsPerFrame))
        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let nonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let bytesPerSample: Int = isFloat ? 4 : 2
        var out: [Float] = []
        out.reserveCapacity(n)

        do {
            try sampleBuffer.withAudioBufferList { bufferList, _ in
                let nbuf = Int(bufferList.count)
                if nbuf == 0 { return }
                let planar = nonInterleaved || (ch > 1 && nbuf >= ch)
                if planar {
                    // one buffer per channel
                    var frames = Int(n)
                    for c in 0..<min(ch, nbuf) {
                        let b = bufferList[c]
                        if b.mData == nil { frames = 0; break }
                        frames = min(frames, Int(b.mDataByteSize) / bytesPerSample)
                    }
                    guard frames > 0 else { return }
                    var acc = [Float](repeating: 0, count: frames)
                    for c in 0..<min(ch, nbuf) {
                        guard let data = bufferList[c].mData else { continue }
                        if isFloat {
                            let p = data.assumingMemoryBound(to: Float.self)
                            for i in 0..<frames { acc[i] += p[i] }
                        } else {
                            let p = data.assumingMemoryBound(to: Int16.self)
                            for i in 0..<frames { acc[i] += Float(p[i]) / 32768.0 }
                        }
                    }
                    let inv = 1.0 / Float(min(ch, nbuf))
                    for i in 0..<frames { out.append(acc[i] * inv) }
                } else {
                    // interleaved single buffer
                    let b = bufferList[0]
                    guard let data = b.mData else { return }
                    var frames = Int(n)
                    frames = min(frames, Int(b.mDataByteSize) / (bytesPerSample * ch))
                    guard frames > 0 else { return }
                    let inv = 1.0 / Float(ch)
                    if isFloat {
                        let p = data.assumingMemoryBound(to: Float.self)
                        for i in 0..<frames {
                            var sum: Float = 0
                            for c in 0..<ch { sum += p[i * ch + c] }
                            out.append(sum * inv)
                        }
                    } else {
                        let p = data.assumingMemoryBound(to: Int16.self)
                        for i in 0..<frames {
                            var sum: Float = 0
                            for c in 0..<ch { sum += Float(p[i * ch + c]) / 32768.0 }
                            out.append(sum * inv)
                        }
                    }
                }
            }
        } catch {
            return nil
        }
        guard !out.isEmpty else { return nil }
        var sumsq = 0.0
        var pk = 0.0
        for v in out {
            let d = Double(v)
            sumsq += d * d
            let a = abs(d)
            if a > pk { pk = a }
        }
        let rms = (sumsq / Double(out.count)).squareRoot()
        return Parsed(samples: out, sampleRate: asbd.mSampleRate, channels: ch, frames: out.count, rms: rms, peak: pk)
    }
}

/// Minimal 16-bit mono PCM WAV writer (header patched on close). Used to pull the captured audio off the phone.
final class WAVWriter {
    private var handle: FileHandle?
    private let sampleRate: Int
    private(set) var bytesWritten = 0

    init?(url: URL, sampleRate: Int) {
        self.sampleRate = sampleRate
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { return nil }
        guard let h = try? FileHandle(forWritingTo: url) else { return nil }
        handle = h
        h.write(WAVWriter.header(dataBytes: 0, sampleRate: sampleRate))
    }

    static func header(dataBytes: Int, sampleRate: Int) -> Data {
        var d = Data(capacity: 44)
        func le32(_ v: UInt32) {
            var x = v.littleEndian
            withUnsafeBytes(of: &x) { d.append(contentsOf: $0) }
        }
        func le16(_ v: UInt16) {
            var x = v.littleEndian
            withUnsafeBytes(of: &x) { d.append(contentsOf: $0) }
        }
        d.append(contentsOf: Array("RIFF".utf8))
        le32(UInt32(36 + dataBytes))
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8))
        le32(16)
        le16(1) // PCM
        le16(1) // mono
        le32(UInt32(sampleRate))
        le32(UInt32(sampleRate * 2))
        le16(2)
        le16(16)
        d.append(contentsOf: Array("data".utf8))
        le32(UInt32(dataBytes))
        return d
    }

    func append(_ samples: [Float]) {
        guard let h = handle, !samples.isEmpty else { return }
        var data = Data(capacity: samples.count * 2)
        for s in samples {
            let clamped = max(-1.0, min(1.0, s))
            var v = Int16(clamped * 32767.0)
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        h.write(data)
        bytesWritten += data.count
    }

    func close() {
        guard let h = handle else { return }
        do {
            try h.seek(toOffset: 0)
            h.write(WAVWriter.header(dataBytes: bytesWritten, sampleRate: sampleRate))
            try h.close()
        } catch {}
        handle = nil
    }
}
