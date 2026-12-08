/// Tracks one physical shutter press. A screen or auto capture that occurs while the button
/// is held consumes that shot too; releasing the button must not create a second scan.
public struct HardwareShutterPress: Sendable {
    private var captureAtPress: Int?

    public init() {}

    public mutating func begin(at captureCount: Int) {
        if captureAtPress == nil { captureAtPress = captureCount }
    }

    public mutating func release(at captureCount: Int) -> Bool {
        let shouldCapture = captureAtPress == captureCount
        cancel()
        return shouldCapture
    }

    public mutating func cancel() { captureAtPress = nil }
}
