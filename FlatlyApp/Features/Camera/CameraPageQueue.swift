import CoreGraphics
import Foundation
import ImageIO
import Observation
import FlatlyCore

/// The photos of one Offscan camera session, staged in the background while the user keeps
/// shooting.
///
/// Each photo goes through `ScanProcessor.stageImport` (full photo stored as the page's `source`,
/// document re-detected on a bounded preview of the still), one at a time so a burst of shots never
/// decodes several 12 MP images at once. Per photo only the page id, its detection and a small
/// (≤ 240 px) thumbnail are kept; the review reloads a downsampled copy when it shows the page.
/// Photos can be removed while shooting (Undo, the "Scanned Pages" sheet).
@MainActor
@Observable
final class CameraPageQueue {
    /// A captured, staged page.
    struct Page: Sendable {
        let id: UUID
        let detection: DetectedDocument
        let focalLength35mm: Double?
    }

    /// One photo taken in this session.
    struct Shot: Identifiable {
        /// A local token made in `add`, not the staged page's id.
        let id: UUID
        /// Perspective-corrected when a sheet was found; nil while staging or if staging failed.
        var thumbnail: CGImage?
        var recipe: PageRenderRecipe
        /// Encoded camera/album bytes, independent of the corrected page's export size.
        let sourceByteCount: Int
        var sourceWidth = 0
        var sourceHeight = 0
        var detectedQuad: Quadrilateral?
        var isStaging = true
    }

    /// Photos taken so far (staged or still staging), in shutter order.
    private(set) var shots: [Shot] = []
    /// The photo added last. Set only by `add` (cleared by `discardAll`), never by a removal, so
    /// Undo always refers to the newest photo.
    private(set) var lastAddedID: UUID?

    var count: Int { shots.count }

    func recipe(for shotID: UUID) -> PageRenderRecipe {
        shots.first { $0.id == shotID }?.recipe ?? ScanPreferences.defaultRecipe
    }

    func setRecipe(_ recipe: PageRenderRecipe, for shotID: UUID) {
        guard let index = shots.firstIndex(where: { $0.id == shotID }) else { return }
        shots[index].recipe = recipe
    }

    /// Refine the provisional 4:3 estimate first with EXIF dimensions and then
    /// with detected edges or the user's latest crop. Use Share's export preferences.
    func estimatedBytes(outlines: [UUID: Quadrilateral] = [:]) -> Int64 {
        shots.reduce(into: Int64(0)) { total, shot in
            let limit = CGFloat((shot.recipe.captureQuality ?? .standard).maxPixelDimension)
            let w = shot.sourceWidth > 0 ? CGFloat(shot.sourceWidth) : limit * 0.75
            let h = shot.sourceHeight > 0 ? CGFloat(shot.sourceHeight) : limit
            let quad = outlines[shot.id] ?? shot.detectedQuad ?? .fullFrame
            func length(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
                hypot((a.x - b.x) * w, (a.y - b.y) * h)
            }
            let width = max(1, (length(quad.topLeft, quad.topRight) + length(quad.bottomLeft, quad.bottomRight)) / 2)
            let height = max(1, (length(quad.topLeft, quad.bottomLeft) + length(quad.topRight, quad.bottomRight)) / 2)
            let scale = min(1, limit / max(width, height))
            total += ScanPreferences.estimatedBytes(width: max(1, Int((width * scale).rounded())),
                                                    height: max(1, Int((height * scale).rounded())))
        }
    }
    @ObservationIgnored private var tasks: [UUID: Task<Page?, Never>] = [:]
    /// The newest staging task: the next photo waits for it, even if its shot was removed.
    @ObservationIgnored private var lastTask: Task<Page?, Never>?

    /// Longest side of the thumbnails (52 pt next to the shutter, 56 pt rows in the sheet, @3x).
    nonisolated private static let thumbnailDimension = 240

    /// Queues a photo for staging after the previously taken ones.
    func add(_ photoData: Data, processor: ScanProcessor, isCameraPhoto: Bool = true,
             recipe: PageRenderRecipe = ScanQuality.standard.scanRecipe) {
        let shotID = UUID()
        let previous = lastTask
        shots.append(Shot(id: shotID, recipe: recipe, sourceByteCount: photoData.count))
        lastAddedID = shotID
        // Release each compressed camera buffer as soon as its file is ready. A quick burst can
        // otherwise retain every full photo until the one-at-a-time staging queue catches up.
        let incoming = Task.detached(priority: .userInitiated) { [weak self] in
            if let dimensions = Self.dimensions(of: photoData) {
                await self?.setDimensions(dimensions, for: shotID)
            }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("scan-" + shotID.uuidString)
            try photoData.write(to: url, options: .atomic)
            return url
        }
        let task = Task.detached(priority: .userInitiated) { [weak self] () -> Page? in
            _ = await previous?.value
            guard let url = try? await incoming.value else {
                await self?.didStage(shotID: shotID, thumbnail: nil)
                return nil
            }
            defer { try? FileManager.default.removeItem(at: url) }
            // Only a thumbnail is made from the preview, so ask for a small one.
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                  let staged = try? await processor.stageImport(imageData: data, previewMaxDimension: Self.thumbnailDimension * 2) else {
                await self?.didStage(shotID: shotID, thumbnail: nil)
                return nil
            }
            var detection = staged.detection
            #if DEBUG
            // The DEBUG demo feed's desk photo: use the sheet's known corners, as its live outline
            // does. The simulator's detector can take a desk plank for the page.
            if isCameraPhoto && DemoCameraFeed.isEnabled {
                detection = DetectedDocument(quad: DemoDeskPhoto.sheetQuad, confidence: 1, source: .segmentation)
            }
            #endif
            let thumbnail = Self.thumbnail(of: staged.image, quad: detection, focalLength35mm: staged.focalLength35mm)
            // `staged.image` (at most `thumbnailDimension * 2` px) is released when this task returns.
            await self?.didStage(shotID: shotID, thumbnail: thumbnail, detectedQuad: detection.quad)
            return Page(id: staged.id, detection: detection, focalLength35mm: staged.focalLength35mm)
        }
        tasks[shotID] = task
        lastTask = task
    }

    /// Register all system-scan pages immediately so review can start while the remaining images are staged.
    /// Each task requests only its own image after the previous task has released its full-resolution buffer.
    func addSystemPages(_ images: CapturedImageQueue, processor: ScanProcessor,
                        recipe: PageRenderRecipe = ScanQuality.standard.scanRecipe) {
        for index in 0..<images.count {
            let shotID = UUID()
            let previous = lastTask
            shots.append(Shot(id: shotID, recipe: recipe, sourceByteCount: 0))
            lastAddedID = shotID
            let task = Task { @MainActor [weak self] () -> Page? in
                _ = await previous?.value
                guard let self, tasks[shotID] != nil else { return nil }
                guard let image = images.image(at: index),
                      let staged = try? await processor.stageSystemPage(image, thumbnailDimension: Self.thumbnailDimension) else {
                    didStage(shotID: shotID, thumbnail: nil)
                    return nil
                }
                setDimensions((image.width, image.height), for: shotID)
                didStage(shotID: shotID, thumbnail: staged.image, detectedQuad: .fullFrame)
                return Page(id: staged.id, detection: staged.detection, focalLength35mm: staged.focalLength35mm)
            }
            tasks[shotID] = task
            lastTask = task
        }
    }

    /// Removes one photo and deletes its staged files (once staging finished). Calling it twice,
    /// or for an unknown id, does nothing.
    func remove(_ shotID: UUID, processor: ScanProcessor) {
        guard let index = shots.firstIndex(where: { $0.id == shotID }), let task = tasks.removeValue(forKey: shotID) else { return }
        shots.remove(at: index)
        Task.detached {
            if let page = await task.value { await processor.discardStagedImport(pageID: page.id) }
        }
    }

    /// The staged page at position `index` of `shots` (waits while it is still staging); nil if
    /// staging failed.
    func page(at index: Int) async -> Page? {
        guard shots.indices.contains(index) else { return nil }
        return await page(for: shots[index].id)
    }

    func page(for shotID: UUID) async -> Page? {
        await tasks[shotID]?.value
    }

    /// Deletes every staged page's files (after staging in progress has finished).
    func discardAll(processor: ScanProcessor) {
        let pending = Array(tasks.values)
        tasks = [:]
        shots = []
        lastAddedID = nil
        Task.detached {
            for task in pending {
                if let page = await task.value { await processor.discardStagedImport(pageID: page.id) }
            }
        }
    }

    private func didStage(shotID: UUID, thumbnail: CGImage?, detectedQuad: Quadrilateral? = nil) {
        // The shot may have been removed meanwhile.
        guard let index = shots.firstIndex(where: { $0.id == shotID }) else { return }
        shots[index].isStaging = false
        shots[index].thumbnail = thumbnail
        shots[index].detectedQuad = detectedQuad
    }

    private func setDimensions(_ dimensions: (Int, Int), for shotID: UUID) {
        guard let index = shots.firstIndex(where: { $0.id == shotID }) else { return }
        shots[index].sourceWidth = dimensions.0
        shots[index].sourceHeight = dimensions.1
    }

    /// No full-size decode on the shutter path. Orient dimensions to match the editor.
    nonisolated private static func dimensions(of data: Data) -> (Int, Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        return (5...8).contains(orientation) ? (height, width) : (width, height)
    }

    /// Same proportions as the final page: the resized frame keeps its aspect, so the focal length
    /// still applies.
    nonisolated private static func thumbnail(of image: CGImage, quad detection: DetectedDocument, focalLength35mm: Double?) -> CGImage? {
        guard let small = try? ImageTransforms().resized(image, maxDimension: thumbnailDimension * 2) else { return nil }
        guard detection.source != .fullFrame,
              let page = try? PerspectiveCorrector().correct(small, to: detection.quad, focalLength35mm: focalLength35mm) else {
            return try? ImageTransforms().resized(small, maxDimension: thumbnailDimension)
        }
        return (try? ImageTransforms().resized(page, maxDimension: thumbnailDimension)) ?? page
    }
}
