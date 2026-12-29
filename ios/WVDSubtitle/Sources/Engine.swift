import Foundation

/// Live matching state machine, ported 1:1 from the Android `SubtitleService.analyzeLoop`
/// (which is itself a port of the PC `live_match.py`):
///   ring buffer -> every 0.25 s take the last 2.2 s -> RMS VAD -> Matcher -> fast / accumulated decision
///   -> per-cue "instance start" de-dup -> Hit.
/// Kept free of AVFoundation / ScreenCaptureKit so it can be exercised by the host self-test.
final class Engine {
    static let SR = 48000
    static let WINDOW_S = 2.2
    static let STEP_S = 0.25
    static let VAD_RMS = 0.004
    static let FAST_VOTES = 22
    static let ACC_TOTAL = 25
    static let ACC_MAX = 10
    static let FAST_RATIO = 3.0
    static let ACC_WINDOW_S = 1.2
    static let ACC_RATIO = 2.0
    static let DEDUP_S = 0.6
    static let DUR_BASE_MS = 3500
    static let MIN_MS = 3500
    static let MAX_MS = 30000
    static let RING = Int((WINDOW_S + 4.0) * Double(SR))

    struct Hit {
        let cue: String
        let clipIndex: Int
        let name: String
        let ja: String
        let zh: String
        let votes: Int
        let durationMs: Int
    }

    let matcher: Matcher
    private let ringLock = NSLock()
    private var ring: [Float]
    private var ringWrite = 0
    private var ringTotal = 0

    // analysis state (only touched on the analysis queue)
    private var acc: [String: [(t: Double, votes: Double, off: Double)]] = [:]
    private var lastHit: [String: [Double]] = [:]
    private var quietSteps = 0
    private var win: [Float]

    /// adaptive step interval (ms), updated by the caller from `lastMatchMs`.
    var stepMs: Int = Int(Engine.STEP_S * 1000)
    /// duration of the last full `step` (ms); -1 if the step returned early (VAD / silence).
    private(set) var lastMatchMs: Double = -1

    init(matcher: Matcher) {
        self.matcher = matcher
        self.ring = [Float](repeating: 0, count: Engine.RING)
        self.win = [Float](repeating: 0, count: Int(Engine.WINDOW_S * Double(Engine.SR)))
    }

    // ---------- ring buffer ----------

    func write(_ samples: [Float]) {
        samples.withUnsafeBufferPointer { p in
            if let base = p.baseAddress { write(base, p.count) }
        }
    }

    func write(_ ptr: UnsafePointer<Float>, _ count: Int) {
        guard count > 0 else { return }
        ringLock.lock()
        defer { ringLock.unlock() }
        var w = ringWrite
        for i in 0..<count {
            ring[w] = ptr[i]
            w += 1
            if w == Engine.RING { w = 0 }
        }
        ringWrite = w
        ringTotal += count
    }

    /// Copy the last n samples (most recent at end) into `out` (count >= n); returns how many were available.
    @discardableResult
    func copyTail(_ out: inout [Float]) -> Int {
        let n0 = out.count
        ringLock.lock()
        defer { ringLock.unlock() }
        let avail = min(ringTotal, Engine.RING)
        let n = min(n0, avail)
        if n <= 0 { return 0 }
        var start = ringWrite - n
        if start < 0 { start += Engine.RING }
        let first = min(n, Engine.RING - start)
        for i in 0..<first { out[i] = ring[start + i] }
        if first < n { for i in 0..<(n - first) { out[first + i] = ring[i] } }
        return n
    }

    var availableSamples: Int {
        ringLock.lock(); defer { ringLock.unlock() }
        return min(ringTotal, Engine.RING)
    }

    // ---------- one analysis step ----------

    /// Take the latest window from the ring and run one match step. Returns a Hit when a new subtitle should show.
    func step(now: Double) -> Hit? {
        let wl = copyTail(&win)
        lastMatchMs = -1
        let sr = Engine.SR
        if wl < sr { return nil }
        let rateN = Int(Engine.STEP_S * Double(sr))
        // RMS of the last 0.25 s
        var sum = 0.0
        let r0 = wl - rateN
        for i in r0..<wl { let v = Double(win[i]); sum += v * v }
        let rms = (sum / Double(rateN)).squareRoot()
        if rms < Engine.VAD_RMS {
            quietSteps += 1
            if quietSteps >= 2 { acc.removeAll(keepingCapacity: true) }
            return nil
        }
        quietSteps = 0
        let tm0 = DispatchTime.now().uptimeNanoseconds
        let res = matcher.match(win, wl, 5)
        lastMatchMs = Double(DispatchTime.now().uptimeNanoseconds - tm0) / 1_000_000.0

        for c in res.cands {
            acc[c.cue, default: []].append((now, Double(c.votes), Double(c.offsetS)))
        }
        // drop entries older than ACC_WINDOW_S
        for (k, list) in acc {
            let keep = list.filter { now - $0.t <= Engine.ACC_WINDOW_S }
            if keep.isEmpty { acc.removeValue(forKey: k) } else { acc[k] = keep }
        }
        guard let top = res.cands.first else { return nil }
        let second: Matcher.Cand? = res.cands.count > 1 ? res.cands[1] : nil
        var cue: String? = nil
        var off: Float = top.offsetS
        if Double(top.votes) >= Double(Engine.FAST_VOTES) && (second == nil || Double(top.votes) >= Engine.FAST_RATIO * Double(second!.votes)) {
            cue = top.cue
        } else {
            // accumulated: scored sorted by (total desc, max desc, cue desc)
            var scored: [(tot: Double, mx: Double, cue: String)] = []
            for (k, list) in acc {
                var tot = 0.0, mx = 0.0
                for x in list { tot += x.votes; mx = max(mx, x.votes) }
                scored.append((tot, mx, k))
            }
            scored.sort { a, b in
                if a.tot != b.tot { return a.tot > b.tot }
                if a.mx != b.mx { return a.mx > b.mx }
                return a.cue > b.cue
            }
            if let first = scored.first {
                let tot = first.tot, mx = first.mx
                let tot2 = scored.count > 1 ? scored[1].tot : 1.0
                if mx >= Double(Engine.ACC_MAX) && tot >= Double(Engine.ACC_TOTAL) && tot >= Engine.ACC_RATIO * tot2 {
                    cue = first.cue
                    if let list = acc[first.cue], let last = list.last { off = Float(last.off) }
                }
            }
        }
        guard let hitCue = cue else { return nil }
        let instStart = now - Double(wl) / Double(sr) + Double(off)
        var seen = lastHit[hitCue] ?? []
        for s in seen where abs(instStart - s) < Engine.DEDUP_S { return nil }
        seen.append(instStart)
        if seen.count > 8 { seen.removeFirst(seen.count - 8) }
        lastHit[hitCue] = seen
        guard let idx = matcher.indexOfCue(hitCue) else { return nil }
        let votes = (top.cue == hitCue) ? top.votes : 0
        let dur = max(Engine.MIN_MS, min(Engine.MAX_MS, matcher.ms[idx] + Engine.DUR_BASE_MS))
        return Hit(cue: hitCue, clipIndex: idx, name: matcher.names[idx], ja: matcher.jas[idx], zh: matcher.zhs[idx], votes: votes, durationMs: dur)
    }
}
