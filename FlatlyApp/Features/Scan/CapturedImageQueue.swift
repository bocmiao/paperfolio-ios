import CoreGraphics

/// The pages of one camera session, handed out one at a time. The queue is their only owner, so
/// each full-size image is released as soon as its page has been processed. A `Task` closure that
/// captures the `[CGImage]` itself would keep every image alive until the whole batch is done.
@MainActor
final class CapturedImageQueue {
    let count: Int
    private var index = 0
    private var imageAt: ((Int) -> CGImage?)?

    init(count: Int, imageAt: @escaping (Int) -> CGImage?) {
        self.count = count
        self.imageAt = imageAt
    }

    func image(at index: Int) -> CGImage? {
        guard (0..<count).contains(index) else { return nil }
        return imageAt?(index)
    }

    /// The next image in capture order, or nil once all have been handed out.
    func next() -> Result<CGImage, CameraError>? {
        guard index < count, let imageAt else { return nil }
        defer { index += 1 }
        if let image = imageAt(index) { return .success(image) }
        return .failure(.noPhotoData)
    }

    /// Drops every image not yet handed out, so `next()` returns nil from now on. Used by Stop:
    /// the images are released at once.
    func discardRemaining() {
        imageAt = nil
    }
}
