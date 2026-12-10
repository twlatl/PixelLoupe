import Foundation

/// What the Assisted Culling Info panel says about one photo (RAW-71): its verdict by the panel's criteria, what
/// rejected it, and the scores behind that. Every value is "—" when the photo hasn't been analyzed.
nonisolated struct CullingInfo: Equatable, Sendable {
    enum Row: CaseIterable, Sendable {
        case verdict
        case rejectedBy
        case subjectFocus
        case eyeFocus
        case eyesOpen
        case faces
        case exposure
        case misfire
        case document

        var title: String {
            switch self {
            case .verdict: String(localized: "Verdict")
            case .rejectedBy: String(localized: "Rejected By")
            case .subjectFocus: String(localized: "Subject Focus")
            case .eyeFocus: String(localized: "Eye Focus")
            case .eyesOpen: String(localized: "Eyes Open")
            case .faces: String(localized: "Faces")
            case .exposure: String(localized: "Exposure")
            case .misfire: String(localized: "Misfire")
            case .document: String(localized: "Document")
            }
        }

        /// The row's localized name; callers outside this file label the row with it.
        var rawValue: String { title }
    }

    static let none = "—"

    private(set) var values: [Row: String] = [:]
    var verdict: CullingCriteria.Verdict?
    /// Why values are missing or incomplete, if they are.
    var note: String?

    subscript(row: Row) -> String { values[row] ?? Self.none }

    /// Nothing to show: no photo.
    init(note: String? = String(localized: "No photo selected.")) {
        self.note = note
    }

    /// `scores` of an analyzed photo, judged by `criteria`; `isOffline` when neither its original nor a Smart Preview
    /// can be read now.
    init(scores: CullingScores, criteria: CullingCriteria, isOffline: Bool) {
        let failures = criteria.failures(scores)
        verdict = failures.isEmpty ? .select : .reject(failures)
        values[.verdict] = failures.isEmpty ? String(localized: "Select") : String(localized: "Reject")
        values[.rejectedBy] = failures.isEmpty ? Self.none : failures.map(\.title).formatted(.list(type: .and))
        let hasEyes = scores.eyesOpenMin >= 0
        let unmeasured = scores.focusPending ? String(localized: "Not measured yet") : String(localized: "Unknown")
        values[.subjectFocus] = Self.score(scores.subjectFocus) ?? unmeasured
        values[.eyeFocus] = !hasEyes ? String(localized: "No eyes detected") : Self.score(scores.eyeFocus) ?? unmeasured
        values[.eyesOpen] = !hasEyes ? String(localized: "No eyes detected") : Self.eyes(least: scores.eyesOpenMin, most: scores.eyesOpenMax)
        values[.faces] = scores.faceCount.formatted()
        values[.exposure] = scores.exposureIssue ? String(localized: "Issue") : String(localized: "OK")
        values[.misfire] = scores.misfire ? String(localized: "Yes") : String(localized: "No")
        values[.document] = scores.document ? String(localized: "Yes") : String(localized: "No")
        if scores.focusPending {
            note = isOffline
                ? String(localized: "The original is offline, so focus will be measured when it or a Smart Preview is available.")
                : String(localized: "Focus will be measured shortly.")
        }
    }

    /// A 0–1 score as 0–100, or nil when unknown.
    private static func score(_ value: Double) -> String? {
        value < 0 ? nil : "\(Int((value * 100).rounded())) / 100"
    }

    /// The panel's Eyes Open bands: everyone's open, everyone's closed, or something in between.
    private static func eyes(least: Double, most: Double) -> String {
        if least >= CullingCriteria.openEyes { return String(localized: "Open") }
        if most < CullingCriteria.closedEyes { return String(localized: "Closed") }
        if least < CullingCriteria.closedEyes, most >= CullingCriteria.openEyes { return String(localized: "Some closed") }
        return String(localized: "Ambiguous")
    }
}

extension CullingInfo {
    /// What to show for `photo` (nil: no photo selected).
    @MainActor init(photo: Photo?, criteria: CullingCriteria, status: PhotoSourceStatus?) {
        guard let photo else { self.init(); return }
        let isOffline = status == .missing
        if photo.isVideo {
            self.init(note: String(localized: "Videos aren't analyzed."))
        } else if photo.cullVersion != CullingAnalyzer.version {
            self.init(note: photo.cullVersion == 0
                ? String(localized: "Not analyzed yet. Click Analyze in Assisted Culling.")
                : String(localized: "Analyzed by a different version of PixelLoupe. Click Analyze in Assisted Culling."))
        } else {
            self.init(scores: CullingScores(photo), criteria: criteria, isOffline: isOffline)
        }
    }
}
