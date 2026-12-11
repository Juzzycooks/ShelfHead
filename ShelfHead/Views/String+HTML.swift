// String HTML detection and stripping.
// Split out of BookDetailView.swift in Batch 512 (code organisation only, no behaviour change).

import SwiftUI

// MARK: - String HTML Stripping

extension String {
    /// Review Low (description paragraphs, 30 October 2026): true when the text has a tag or an
    /// entity, i.e. it needs the HTML parser. Plain text goes through the parser otherwise and
    /// loses its newlines (HTML collapses them).
    nonisolated var looksLikeHTML: Bool {
        range(of: "<[A-Za-z/!]", options: .regularExpression) != nil
            || range(of: "&#?[A-Za-z0-9]+;", options: .regularExpression) != nil
    }

    var strippingHTML: String {
        guard looksLikeHTML else { return trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let data = self.data(using: .utf8) else { return self }
        guard let attr = try? NSAttributedString(
            data: data,
            options: [.documentType: NSAttributedString.DocumentType.html,
                      .characterEncoding: String.Encoding.utf8.rawValue],
            documentAttributes: nil
        ) else { return self }
        return attr.string.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
