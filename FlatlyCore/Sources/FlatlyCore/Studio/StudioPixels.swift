/// Colour separation for red and blue ink on ordinary monochrome worksheets.
public enum WorksheetInk: String, CaseIterable, Sendable {
    case none, red, blue, redAndBlue

    public func removes(red: UInt8, green: UInt8, blue: UInt8) -> Bool {
        let r = Int(red), g = Int(green), b = Int(blue)
        let redInk = r >= 68 && r - g >= 30 && r - b >= 24
        let blueInk = b >= 65 && b - r >= 28 && b - g >= 15
        switch self {
        case .none: return false
        case .red: return redInk
        case .blue: return blueInk
        case .redAndBlue: return redInk || blueInk
        }
    }
}

public enum StudioGeometry {
    /// Both halves are nonempty and share the same cut so even odd widths lose no column.
    public static func cutColumn(width: Int, seam: Double) -> Int? {
        guard width >= 2, seam.isFinite, seam > 0, seam < 1 else { return nil }
        return min(width - 1, max(1, Int((Double(width) * seam).rounded())))
    }
}
