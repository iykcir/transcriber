import Synchronization

/// Whether a system-audio capture has delivered any audio yet. ScreenCaptureKit only delivers
/// audio while something is playing, and never without System Audio Recording permission, so
/// no sample is not an error by itself: AppModel shows a hint after a few silent seconds and
/// the denied copy only when Stop finds nothing was recorded. Set from the capture queue,
/// read on the main actor; once set it stays set.
public final class FirstSampleFlag: Sendable {
    private let value = Mutex(false)

    public init() {}

    /// Call from any thread, for every sample.
    public func set() { value.withLock { $0 = true } }

    public var isSet: Bool { value.withLock { $0 } }
}
