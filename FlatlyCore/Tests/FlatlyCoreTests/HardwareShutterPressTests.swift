import Testing
@testable import FlatlyCore

struct HardwareShutterPressTests {
    @Test func onePhysicalPressReleasesExactlyOnce() {
        var press = HardwareShutterPress()
        let strayRelease = press.release(at: 0)
        press.begin(at: 0)
        press.begin(at: 0)
        let first = press.release(at: 0)
        let repeatRelease = press.release(at: 0)
        press.begin(at: 1)
        let next = press.release(at: 1)
        #expect([strayRelease, first, repeatRelease, next] == [false, true, false, true])
    }

    @Test func interruptedPressAndInterveningAutoCaptureAreIgnored() {
        var press = HardwareShutterPress()
        press.begin(at: 4)
        press.cancel()
        let cancelled = press.release(at: 4)
        press.begin(at: 4)
        press.begin(at: 5)
        let afterAutoCapture = press.release(at: 5)
        press.begin(at: 5)
        let next = press.release(at: 5)
        #expect([cancelled, afterAutoCapture, next] == [false, false, true])
    }
}
