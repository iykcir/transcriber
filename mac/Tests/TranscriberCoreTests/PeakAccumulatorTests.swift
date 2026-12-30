import Testing
import Foundation
@testable import TranscriberCore

private func pcm(_ samples: [Int16]) -> Data {
    var d = Data()
    for s in samples {
        let u = UInt16(bitPattern: s)
        d.append(UInt8(u & 0xff))
        d.append(UInt8(u >> 8))
    }
    return d
}

private func run(_ chunks: [Data], sampleRate: Int, blockSize: Int = 64, buckets: Int) -> Waveform {
    var acc = PeakAccumulator(sampleRate: sampleRate, blockSize: blockSize)
    for c in chunks { acc.push(c) }
    return acc.finish(bucketCount: buckets)
}

@Suite struct PeakAccumulatorTests {
    @Test func durationComesFromTheSampleCount() {
        let r = run([pcm(Array(repeating: 0, count: 16000))], sampleRate: 8000, buckets: 10)
        #expect(r.duration == 2)
        #expect(r.peaks.count == 10)
    }

    @Test func singleSpikeLandsInTheRightBucketOnly() {
        var s = [Int16](repeating: 0, count: 10000)
        s[7500] = -16384
        let r = run([pcm(s)], sampleRate: 8000, blockSize: 50, buckets: 4)
        #expect(r.peaks == [0, 0, 0, 0.5])
    }

    @Test func resultDoesNotDependOnChunkingIncludingOddByteSplits() {
        let s: [Int16] = (0..<9001).map { i in
            let envelope = Double(i % 997) / 997
            let wave = sin(Double(i) / 37) * 30000
            return Int16((wave * envelope).rounded())
        }
        let whole = pcm(s)
        let expected = run([whole], sampleRate: 8000, blockSize: 64, buckets: 120)
        let cuts = [1, 3, 777, 1001, 4095, 9999, 18001]
        var chunks: [Data] = []
        var prev = 0
        for c in cuts {
            chunks.append(whole.subdata(in: prev..<min(c, whole.count)))
            prev = min(c, whole.count)
        }
        chunks.append(whole.subdata(in: prev..<whole.count))
        #expect(run(chunks, sampleRate: 8000, blockSize: 64, buckets: 120) == expected)
    }

    @Test func slicesWithNonZeroStartIndexAreHandled() {
        let backing = Data([0xAA]) + pcm([100, -200, 300, -32768])
        let slice = backing[1...]
        #expect(slice.startIndex == 1)
        let r = run([slice], sampleRate: 4, blockSize: 1, buckets: 4)
        let expected: [Double] = [100, 200, 300].map { Double($0) / 32768 } + [1]
        #expect(r.peaks == expected)
    }

    @Test func fewerSamplesThanBucketsGivesOneBucketPerSampleAndEmptyGivesOneSilentBucket() {
        #expect(run([pcm([1, 2, 3])], sampleRate: 8000, buckets: 800).peaks.count == 3)
        #expect(run([], sampleRate: 8000, buckets: 800) == Waveform(peaks: [0], duration: 0))
    }
}
