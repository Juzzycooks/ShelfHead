// One row of Book Detail's chapter sheet.
// Split out of BookDetailView.swift in Batch 512 (code organisation only, no behaviour change).

import SwiftUI

// MARK: - Chapter Row

struct ChapterRow: View {
    let chapter: Chapter
    /// P-5 (REVIEW_2026-09-14_DESIGN.md): the book's current position, in seconds —
    /// live playback position when this chapter's book is the one actually playing,
    /// otherwise the book's last-saved progress translated into seconds (see
    /// `BookDetailView.chapterProgressPosition`). Used only to shade this row as
    /// finished / in-progress; it drives no playback decision here.
    let currentPosition: Double
    let onTap: () -> Void

    private var chapterDuration: Double { max(chapter.end - chapter.start, 0) }

    /// Fraction of *this chapter* already heard, 0...1.
    private var chapterProgress: Double {
        guard chapterDuration > 0 else { return 0 }
        return min(max((currentPosition - chapter.start) / chapterDuration, 0), 1)
    }

    private var isFinished: Bool { currentPosition >= chapter.end }
    private var isInProgress: Bool { currentPosition > chapter.start && currentPosition < chapter.end }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                // P-5: a finished tick / thin in-progress bar so this list answers
                // "where am I" per chapter without opening one to find out.
                chapterStatusIndicator
                    .frame(width: 16)

                Typo.rowTitle(Text(chapter.title))
                    .foregroundStyle(Color.shelfCream)
                    .lineLimit(1)

                Spacer()

                // P-5: duration ("15m") is the trailing column now — the useful figure
                // at a glance. The absolute book-clock timestamp that used to sit here
                // (e.g. "15:51:32" on a long book) added nothing actionable visually;
                // it's kept in the accessibility value below instead.
                Typo.figure(Text(chapterDuration.formattedDuration))
                    .foregroundStyle(Color.shelfMuted)
            }
            .padding(.vertical, 10)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(chapter.title)
        .accessibilityValue(accessibilityValueText)
        .accessibilityHint("Plays from this chapter")
    }

    @ViewBuilder
    private var chapterStatusIndicator: some View {
        if isFinished {
            Typo.supporting(Image(systemName: "checkmark.circle.fill"))
                .foregroundStyle(Color.shelfAccentText)
        } else if isInProgress {
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.shelfMuted.opacity(0.3))
                    .frame(width: 16, height: 4)
                Capsule()
                    .fill(Color.shelfAmber)
                    .frame(width: 16 * chapterProgress, height: 4)
            }
        } else {
            Color.clear.frame(width: 16, height: 4)
        }
    }

    /// Same base wording this accessibility value always had ("Starts at …, … long") —
    /// P-5 keeps the absolute timestamp here even though it's off the visual row, plus
    /// an explicit finished/in-progress callout matching the tick/bar shown visually.
    private var accessibilityValueText: String {
        var parts = [String(localized: "Starts at \(chapter.start.formattedTime)", comment: "VoiceOver: chapter start time; %@ is a timestamp"), String(localized: "\(chapterDuration.formattedDuration) long", comment: "VoiceOver: chapter length; %@ is a duration")]
        if isFinished {
            parts.append(String(localized: "Finished", comment: "VoiceOver: chapter or episode status"))
        } else if isInProgress {
            parts.append(String(localized: "\(Int(chapterProgress * 100)) percent played", comment: "VoiceOver: %lld is a percentage"))
        }
        return parts.joined(separator: ", ")
    }
}
