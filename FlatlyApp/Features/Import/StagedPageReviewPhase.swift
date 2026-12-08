import Foundation
import FlatlyCore

/// Leave an arrived result owned by its existing staging task while a discard dialog is open.
enum StagedPageAction: Equatable {
    case hold, skip, save, adjust

    init(detection: DetectedDocument?, automaticallyAccepts: Bool, confirmingDiscard: Bool) {
        if confirmingDiscard { self = .hold }
        else if let detection {
            self = automaticallyAccepts && detection.hasReliableEdges ? .save : .adjust
        } else { self = .skip }
    }
}

/// Prefetch, the currently visible stage, and a resumed discard dialog share the same disk page.
/// The consumer takes ownership when saving or showing the result. Discard takes every remainder.
struct StagedImportTasks {
    typealias Work = Task<ScanProcessor.StagedImport?, Never>
    private var pending: [Int: Work] = [:]

    mutating func task(at index: Int, start: () -> Work) -> Work {
        if let existing = pending[index] { return existing }
        let work = start()
        pending[index] = work
        return work
    }

    mutating func received(at index: Int, action: StagedPageAction) {
        if action != .hold { pending[index] = nil }
    }

    mutating func take(at index: Int) -> Work? { pending.removeValue(forKey: index) }

    mutating func takeAll() -> [Work] {
        defer { pending.removeAll() }
        return Array(pending.values)
    }
}

/// State machine of `StagedPageReview`.
enum StagedPageReviewPhase {
    /// Loading (or waiting for) page `index` (0-based) so its corners can be shown.
    case staging(index: Int)
    /// The user is adjusting the corners of page `index`.
    case adjusting(index: Int, staged: ScanProcessor.StagedImport)
    /// Waiting for the perspective-corrected pages and inserting them into the document.
    case saving
}
