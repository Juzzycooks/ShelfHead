// A rectangle grown above and below its bounds, for taller chip hit areas.
// Split out of BookDetailView.swift in Batch 512 (code organisation only, no behaviour change).

import SwiftUI

/// A rectangle grown by `amount` above and below its bounds only — a taller hit area for
/// chips that sit side by side (critique 2026-10-05, Book Detail).
struct VerticalOutsetRect: Shape {
    let amount: CGFloat
    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: 0, dy: -amount))
    }
}
