import Foundation

/// Swift port of the PC / Android `Matcher` (STFT -> peaks -> hashes -> votes).
/// Allocation-light hot path: scratch buffers are reused between calls.
///
/// Index files (little-endian, produced by the Android `make_assets.py`):
///   fp_hashes.bin   uint32[nHashes]            sorted hash keys
///   fp_offsets.bin  int32[nHashes + 1]         start index in fp_cids / fp_frames
///   fp_cids.bin     uint16[nEntries]           clip (= cue line) id per posting
///   fp_frames.bin   uint16[nEntries]           reference-frame index per posting
///   lines.tsv       sheet, cue, ms, name, ja, zh  (one line per clip id)
final class Matcher: @unchecked Sendable {
    static let SR = 48000
    static let NFFT = 1024
    static let HOP = 256
    static let NEIGH_F = 4
    static let NEIGH_T = 3
    static let PEAKS_PER_FRAME = 5
    static let MAX_POSTING = 200
    static let NBINS = 400

    struct Cand {
        var clipId: Int
        var votes: Int
        var offsetFrames: Int
        var offsetS: Float
        var sheet: String
        var cue: String
    }

    struct Result {
        var cands: [Cand]
        var nTotal: Int
    }

    struct QueryHashes {
        var h: [Int32]
        var fr: [Int32]
        var n: Int
    }

    private let hashes: [Int32]
    private let offsets: [Int32]
    private let cids: [UInt16]
    private let frames: [UInt16]
    let nHashes: Int
    let nEntries: Int

    private(set) var sheets: [String] = []
    private(set) var cues: [String] = []
    private(set) var names: [String] = []
    private(set) var jas: [String] = []
    private(set) var zhs: [String] = []
    private(set) var ms: [Int] = []
    private var cueIndex: [String: Int] = [:]

    // ---------- scratch buffers (reused) ----------
    private var nF = 0
    private var S: [Double] = []
    private var L: [Double] = []
    private var M1: [Double] = []
    private var M2: [Double] = []
    private var pkF: [Int32] = []
    private var pkB: [Int32] = []
    private var nPk = 0
    private var qh: [Int32] = []
    private var qf: [Int32] = []
    private var nQ = 0
    private var st: [Int32] = []
    private var ln: [Int32] = []
    private var fq: [Int32] = []
    private var htKeys: [Int32] = []
    private var htVals: [Int32] = []
    private var htUsed: [Int32] = []
    private var htMask = 0
    private var seenClip: [Bool] = []
    private var bestV: [Int32] = []
    private var bestO: [Int32] = []
    private var touched: [Int32] = []

    // ---------- constants ----------
    private static let HANN: [Float] = {
        var h = [Float](repeating: 0, count: NFFT)
        for i in 0..<NFFT {
            h[i] = Float(0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(NFFT - 1)))
        }
        return h
    }()

    private static let FFT_COS: [Double] = {
        var c = [Double](repeating: 0, count: NFFT / 2)
        for i in 0..<(NFFT / 2) { c[i] = cos(-2 * Double.pi * Double(i) / Double(NFFT)) }
        return c
    }()

    private static let FFT_SIN: [Double] = {
        var s = [Double](repeating: 0, count: NFFT / 2)
        for i in 0..<(NFFT / 2) { s[i] = sin(-2 * Double.pi * Double(i) / Double(NFFT)) }
        return s
    }()

    private static let THR: Double = log1p(50.0 * 0.01)
    private var candB = [Int](repeating: 0, count: NBINS)
    private var candV = [Double](repeating: 0, count: NBINS)

    private var re = [Double](repeating: 0, count: NFFT)
    private var im = [Double](repeating: 0, count: NFFT)

    // ---------- loading ----------

    /// Copies a little-endian binary blob into a typed array (alignment-safe: memcpy into an aligned buffer).
    static func loadArray<T>(_ data: Data, _ type: T.Type) -> [T] {
        let stride = MemoryLayout<T>.stride
        let n = data.count / stride
        if n == 0 { return [] }
        let buf = UnsafeMutableRawBufferPointer.allocate(byteCount: n * stride, alignment: MemoryLayout<T>.alignment)
        defer { buf.deallocate() }
        data.copyBytes(to: buf)
        let typed = buf.bindMemory(to: T.self)
        return Array(typed)
    }

    /// Load from a directory that contains the five index files (app bundle resources or a test folder).
    static func load(directory: URL) throws -> Matcher {
        let hashesData = try Data(contentsOf: directory.appendingPathComponent("fp_hashes.bin"))
        let offsetsData = try Data(contentsOf: directory.appendingPathComponent("fp_offsets.bin"))
        let cidsData = try Data(contentsOf: directory.appendingPathComponent("fp_cids.bin"))
        let framesData = try Data(contentsOf: directory.appendingPathComponent("fp_frames.bin"))
        let hashes = loadArray(hashesData, Int32.self)
        let offsets = loadArray(offsetsData, Int32.self)
        let cids = loadArray(cidsData, UInt16.self)
        let frames = loadArray(framesData, UInt16.self)
        let m = Matcher(hashes: hashes, offsets: offsets, cids: cids, frames: frames)
        let linesURL = directory.appendingPathComponent("lines.tsv")
        let text = try String(contentsOf: linesURL, encoding: .utf8)
        m.parseLines(text)
        return m
    }

    private init(hashes: [Int32], offsets: [Int32], cids: [UInt16], frames: [UInt16]) {
        self.hashes = hashes
        self.offsets = offsets
        self.cids = cids
        self.frames = frames
        self.nHashes = hashes.count
        self.nEntries = cids.count
    }

    private func parseLines(_ text: String) {
        var rows: [[String]] = []
        rows.reserveCapacity(20000)
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            var s = String(line)
            if s.hasSuffix("\r") { s.removeLast() }
            if s.isEmpty { continue }
            let p = s.components(separatedBy: "\t")
            if p.count < 6 { continue }
            rows.append(p)
        }
        let n = rows.count
        sheets = [String](repeating: "", count: n)
        cues = [String](repeating: "", count: n)
        names = [String](repeating: "", count: n)
        jas = [String](repeating: "", count: n)
        zhs = [String](repeating: "", count: n)
        ms = [Int](repeating: 0, count: n)
        for i in 0..<n {
            let p = rows[i]
            sheets[i] = p[0]
            cues[i] = p[1]
            ms[i] = Int(p[2]) ?? 0
            names[i] = p[3]
            jas[i] = p[4]
            zhs[i] = p[5]
            cueIndex[cues[i]] = i
        }
        seenClip = [Bool](repeating: false, count: n)
        bestV = [Int32](repeating: 0, count: n)
        bestO = [Int32](repeating: 0, count: n)
        touched = [Int32](repeating: 0, count: n)
    }

    func indexOfCue(_ cue: String) -> Int? { cueIndex[cue] }

    // ---------- signal part ----------

    /// In-place radix-2 complex FFT of size NFFT using the precomputed twiddle table.
    private func fft() {
        let n = Matcher.NFFT
        let cosT = Matcher.FFT_COS
        let sinT = Matcher.FFT_SIN
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                // bit reversal
                var j = 0
                for i in 1..<n {
                    var bit = n >> 1
                    while (j & bit) != 0 {
                        j ^= bit
                        bit >>= 1
                    }
                    j ^= bit
                    if i < j {
                        let t = rp[i]; rp[i] = rp[j]; rp[j] = t
                        let t2 = ip[i]; ip[i] = ip[j]; ip[j] = t2
                    }
                }
                var len = 2
                while len <= n {
                    let halfLen = len >> 1
                    let step = n / len
                    var i = 0
                    while i < n {
                        for jj in 0..<halfLen {
                            let wr = cosT[jj * step]
                            let wi = sinT[jj * step]
                            let u = i + jj
                            let v = i + jj + halfLen
                            let xr = rp[v] * wr - ip[v] * wi
                            let xi = rp[v] * wi + ip[v] * wr
                            rp[v] = rp[u] - xr
                            ip[v] = ip[u] - xi
                            rp[u] += xr
                            ip[u] += xi
                        }
                        i += len
                    }
                    len <<= 1
                }
            }
        }
    }

    /// Magnitude spectrum into S (nF x 400), same framing as numpy stft_mag
    /// (float32 frame product, double-precision FFT).
    func stftInto(_ x: [Float], _ xlen: Int) {
        let pad = Matcher.NFFT / 2
        let padded = xlen + 2 * pad
        var n = 1 + (padded - Matcher.NFFT) / Matcher.HOP
        if n <= 0 { n = 0 }
        nF = n
        if n == 0 { return }
        let need = n * Matcher.NBINS
        if S.count < need {
            S = [Double](repeating: 0, count: need)
            L = [Double](repeating: 0, count: need)
            M1 = [Double](repeating: 0, count: need)
            M2 = [Double](repeating: 0, count: need)
        }
        let hann = Matcher.HANN
        let nfft = Matcher.NFFT
        let hop = Matcher.HOP
        let nbins = Matcher.NBINS
        for t in 0..<n {
            let start = t * hop - pad
            for i in 0..<nfft {
                let xi = start + i
                var prod: Float = 0
                if xi >= 0 && xi < xlen { prod = x[xi] * hann[i] }
                re[i] = Double(prod)
                im[i] = 0
            }
            fft()
            let base = t * nbins
            for b in 0..<nbins {
                S[base + b] = (re[b] * re[b] + im[b] * im[b]).squareRoot()
            }
        }
    }

    /// Peaks (ordered by frame asc, then value desc, ties bin asc), up to PEAKS_PER_FRAME per frame.
    func peaksInto() {
        let n = nF
        let f = Matcher.NBINS
        nPk = 0
        if n == 0 { return }
        let need = n * f
        for i in 0..<need { L[i] = log1p(S[i] * 50.0) }
        let nt = Matcher.NEIGH_T
        let nf = Matcher.NEIGH_F
        // time max: window 2*NEIGH_T+1
        for i in 0..<n {
            let lo = max(0, i - nt), hi = min(n - 1, i + nt)
            let base = i * f
            for b in 0..<f { M1[base + b] = -1 }
            for r in lo...hi {
                let rb = r * f
                for b in 0..<f {
                    let v = L[rb + b]
                    if v > M1[base + b] { M1[base + b] = v }
                }
            }
        }
        // freq max: window 2*NEIGH_F+1
        for i in 0..<n {
            let base = i * f
            for b in 0..<f {
                let lo = max(0, b - nf), hi = min(f - 1, b + nf)
                var m = -1.0
                for c in lo...hi {
                    let v = M1[base + c]
                    if v > m { m = v }
                }
                M2[base + b] = m
            }
        }
        let cap = n * Matcher.PEAKS_PER_FRAME
        if pkF.count < cap {
            pkF = [Int32](repeating: 0, count: cap)
            pkB = [Int32](repeating: 0, count: cap)
        }
        let thr = Matcher.THR
        for i in 0..<n {
            let base = i * f
            var cnt = 0
            for b in 0..<f {
                let v = L[base + b]
                if v == M2[base + b] && v > thr {
                    candB[cnt] = b
                    candV[cnt] = v
                    cnt += 1
                }
            }
            if cnt == 0 { continue }
            // pick top PEAKS_PER_FRAME by (value desc, bin asc)
            let take = min(Matcher.PEAKS_PER_FRAME, cnt)
            for k in 0..<take {
                var bi = -1
                var bv = -1.0
                var bb = Int.max
                for j in k..<cnt {
                    if candV[j] > bv || (candV[j] == bv && candB[j] < bb) {
                        bv = candV[j]; bb = candB[j]; bi = j
                    }
                }
                let tb = candB[k]; let tv = candV[k]
                candB[k] = candB[bi]; candV[k] = candV[bi]
                candB[bi] = tb; candV[bi] = tv
                pkB[nPk] = Int32(candB[k])
                pkF[nPk] = Int32(i)
                nPk += 1
            }
        }
    }

    func queryInto(_ x: [Float], _ xlen: Int) {
        stftInto(x, xlen)
        peaksInto()
        let P = nPk
        if qh.count < P * 6 {
            qh = [Int32](repeating: 0, count: max(P * 6, 64))
            qf = [Int32](repeating: 0, count: max(P * 6, 64))
        }
        var n = 0
        for i in 0..<P {
            let f1 = pkF[i]
            let b1 = pkB[i]
            var k = 0
            var j = i + 1
            while j < P {
                let dt = pkF[j] - f1
                if dt <= 0 { j += 1; continue }
                if dt > 94 { break }
                k += 1
                if k > 5 { break }
                let df = pkB[j] - b1
                if df < -100 || df > 100 || df == 0 { j += 1; continue }
                let h: Int32 = (b1 & 0x3FF) | (((df + 128) & 0xFF) << 10) | ((dt & 0x3F) << 18)
                if n == qh.count {
                    qh.append(contentsOf: [Int32](repeating: 0, count: qh.count))
                    qf.append(contentsOf: [Int32](repeating: 0, count: qf.count))
                }
                qh[n] = h
                qf[n] = f1
                n += 1
                j += 1
            }
        }
        nQ = n
    }

    /// Test helper: run queryInto and return a copy of the query hashes / anchor frames.
    func queryHashesCopy(_ x: [Float]) -> QueryHashes {
        queryInto(x, x.count)
        return QueryHashes(h: Array(qh[0..<nQ]), fr: Array(qf[0..<nQ]), n: nQ)
    }

    var lastPeakCount: Int { nPk }

    private func lowerBound(_ h: Int32) -> Int {
        var lo = 0, hi = nHashes
        while lo < hi {
            let mid = (lo + hi) >> 1
            let v = hashes[mid]
            if v < h { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private func ensureHt(_ nTotal: Int) {
        var size = 1 << 12
        while size < nTotal * 2 { size <<= 1 }
        if htKeys.count < size {
            htKeys = [Int32](repeating: 0, count: size)
            htVals = [Int32](repeating: 0, count: size)
            htUsed = [Int32](repeating: 0, count: size)
        }
        htMask = size - 1
    }

    @inline(__always) private static func mix(_ k0: Int32) -> Int32 {
        var k = k0
        k ^= Int32(bitPattern: UInt32(bitPattern: k) >> 16)
        k = k &* 0x7feb352d
        k ^= Int32(bitPattern: UInt32(bitPattern: k) >> 15)
        k = k &* Int32(bitPattern: 0x846ca68b)
        k ^= Int32(bitPattern: UInt32(bitPattern: k) >> 16)
        return k
    }

    /// Match the given window; result lists candidates sorted by votes desc (ties clip id asc).
    func match(_ x: [Float], _ xlen: Int, _ topk: Int) -> Result {
        var cands: [Cand] = []
        cands.reserveCapacity(topk)
        queryInto(x, xlen)
        let nq = nQ
        if nq == 0 { return Result(cands: cands, nTotal: 0) }
        if st.count < nq {
            st = [Int32](repeating: 0, count: nq)
            ln = [Int32](repeating: 0, count: nq)
            fq = [Int32](repeating: 0, count: nq)
        }
        var m = 0
        var nTotal = 0
        for i in 0..<nq {
            let pos = lowerBound(qh[i])
            if pos >= nHashes || hashes[pos] != qh[i] { continue }
            let s = Int(offsets[pos])
            let e = Int(offsets[pos + 1])
            let len = e - s
            if len > Matcher.MAX_POSTING { continue }
            st[m] = Int32(s); ln[m] = Int32(len); fq[m] = qf[i]; m += 1
            nTotal += len
        }
        if m == 0 { return Result(cands: cands, nTotal: nTotal) }
        ensureHt(nTotal)
        let mask = htMask
        var usedN = 0
        for i in 0..<m {
            let s = Int(st[i]); let len = Int(ln[i]); let ff = Int(fq[i])
            for k in 0..<len {
                let ent = s + k
                let cid = Int(cids[ent])
                let fr = Int(frames[ent])
                let off = ff - fr
                if off <= -4000 || off >= 4000 { continue }
                let key = Int32((cid << 16) | (off + 8000))
                var slot = Int(UInt32(bitPattern: Matcher.mix(key)) & UInt32(mask))
                while true {
                    let cur = htKeys[slot]
                    if cur == 0 {
                        htKeys[slot] = key; htVals[slot] = 1; htUsed[usedN] = Int32(slot); usedN += 1
                        break
                    }
                    if cur == key { htVals[slot] += 1; break }
                    slot = (slot + 1) & mask
                }
            }
        }
        // per-clip best offset
        var nt = 0
        for i in 0..<usedN {
            let slot = Int(htUsed[i])
            let key = htKeys[slot]
            let v = htVals[slot]
            let cid = Int(key >> 16)
            let off = Int(key & 0xFFFF) - 8000
            if !seenClip[cid] {
                seenClip[cid] = true; bestV[cid] = v; bestO[cid] = Int32(off); touched[nt] = Int32(cid); nt += 1
            } else if v > bestV[cid] {
                bestV[cid] = v; bestO[cid] = Int32(off)
            }
        }
        // top-k by (votes desc, cid asc)
        let take = min(topk, nt)
        for t in 0..<take {
            var bi = -1
            var bv: Int32 = -1
            var bc = Int.max
            for i in t..<nt {
                let cid = Int(touched[i])
                let v = bestV[cid]
                if v > bv || (v == bv && cid < bc) { bv = v; bc = cid; bi = i }
            }
            let tmp = touched[bi]; touched[bi] = touched[t]; touched[t] = tmp
            let cid = Int(touched[t])
            cands.append(Cand(clipId: cid, votes: Int(bestV[cid]), offsetFrames: Int(bestO[cid]),
                              offsetS: Float(bestO[cid]) * Float(Matcher.HOP) / Float(Matcher.SR),
                              sheet: sheets[cid], cue: cues[cid]))
        }
        for i in 0..<nt { seenClip[Int(touched[i])] = false }
        for i in 0..<usedN {
            let slot = Int(htUsed[i])
            htKeys[slot] = 0
            htVals[slot] = 0
        }
        return Result(cands: cands, nTotal: nTotal)
    }
}
