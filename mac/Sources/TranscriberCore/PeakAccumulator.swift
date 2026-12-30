import Foundation

/// Peaks (0...1) and duration (seconds) of a decoded audio stream.
public struct Waveform: Equatable, Sendable {
    public var peaks: [Double]
    public var duration: Double

    public init(peaks: [Double], duration: Double) {
        self.peaks = peaks
        self.duration = duration
    }
}

/// Computes waveform peaks while 16-bit little-endian PCM streams in, so memory
/// stays small however long the file is. Keeps the peak of every `blockSize`
/// samples; `finish` merges those block peaks into the requested bucket count.
public struct PeakAccumulator: Sendable {
    private let sampleRate: Int
    private let blockSize: Int
    private var blockPeaks: [Int32] = []
    private var blockMax: Int32 = 0
    private var inBlock = 0
    private var totalSamples = 0
    /// An odd trailing byte carried into the next chunk.
    private var carry: UInt8?

    public init(sampleRate: Int, blockSize: Int = 64) {
        self.sampleRate = sampleRate
        self.blockSize = blockSize
    }

    public mutating func push(_ chunk: Data) {
        var low: UInt8? = carry
        carry = nil
        for byte in chunk {
            guard let lo = low else {
                low = byte
                continue
            }
            low = nil
            let sample = Int16(bitPattern: UInt16(lo) | (UInt16(byte) << 8))
            let v = abs(Int32(sample))
            if v > blockMax { blockMax = v }
            inBlock += 1
            totalSamples += 1
            if inBlock == blockSize {
                blockPeaks.append(blockMax)
                blockMax = 0
                inBlock = 0
            }
        }
        carry = low
    }

    public mutating func finish(bucketCount: Int) -> Waveform {
        if inBlock > 0 {
            blockPeaks.append(blockMax)
            blockMax = 0
            inBlock = 0
        }
        let buckets = max(1, min(bucketCount, totalSamples))
        let blocks = blockPeaks.count
        var peaks = [Double](repeating: 0, count: buckets)
        if blocks > 0 {
            for b in 0..<buckets {
                let start = (b * blocks) / buckets
                let end = max(start + 1, ((b + 1) * blocks) / buckets)
                var m: Int32 = 0
                for i in start..<min(end, blocks) where blockPeaks[i] > m { m = blockPeaks[i] }
                peaks[b] = Double(m) / 32768
            }
        }
        return Waveform(peaks: peaks, duration: Double(totalSamples) / Double(sampleRate))
    }
}
