import SwiftUI

/// The four slates about HDR editing, shown when it's turned on in Settings ▸ General (RAW-350).
struct HDRGuideView: View {
    struct Slate: Equatable {
        /// The picture on the left, in the asset catalog (drawn by `Design/HDRGuide/make-cards.swift`). A symbol stands in
        /// for one that's missing.
        var imageName: String
        var symbol: String
        var title: String
        var text: String
    }

    /// Pictures fill a square, ``pictureSide`` points a side (700 × 700 pixels); others are cropped to it.
    static let slates = [
        Slate(imageName: "HDRGuide1", symbol: "sun.max", title: String(localized: "High Dynamic Range"),
              text: String(localized: "Edit, view and export photos with highlights brighter than an ordinary display's white, for more depth and realism. How they look depends on your display and the light in the room.")),
        Slate(imageName: "HDRGuide2", symbol: "chart.bar.xaxis", title: String(localized: "Read the Histogram"),
              text: String(localized: "The histogram's left half is SDR, and its right half is HDR, with a dashed line at each stop. The shaded part is brighter than your display can show right now.")),
        Slate(imageName: "HDRGuide3", symbol: "circle.lefthalf.striped.horizontal", title: String(localized: "Visualize HDR"),
              text: String(localized: "See which parts of the photo are brighter than SDR white, in a different color for each stop. It helps even when your display can't show HDR.")),
        Slate(imageName: "HDRGuide4", symbol: "rectangle.split.2x1", title: String(localized: "Preview for SDR Display"),
              text: String(localized: "See how the photo looks on displays without HDR, or drag a line between HDR and SDR to compare them. The SDR Rendition sliders adjust it.")),
    ]
    static let pictureSide: CGFloat = 350

    @Environment(\.dismiss) private var dismiss
    @State private var index: Int

    init(page: Int = 0) { _index = State(initialValue: page) }

    private var slate: Slate { Self.slates[index] }
    private var isLast: Bool { index == Self.slates.count - 1 }

    var body: some View {
        HStack(spacing: 0) {
            picture
                .frame(width: Self.pictureSide, height: Self.pictureSide)
                .clipped()
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(verbatim: "\(index + 1)/\(Self.slates.count)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .accessibilityLabel(Text("Page \(index + 1) of \(Self.slates.count)"))
                        .accessibilityIdentifier("hdrGuidePage")
                    Spacer()
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(Text("Close"))
                        .keyboardShortcut(.cancelAction)
                }
                Text(slate.title)
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(slate.text)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                HStack {
                    Spacer()
                    if index > 0 {
                        Button("Back") { index -= 1 }
                            .accessibilityIdentifier("hdrGuideBack")
                    }
                    Button(isLast ? String(localized: "Close") : String(localized: "Next")) {
                        if isLast { dismiss() } else { index += 1 }
                    }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("hdrGuideNext")
                }
            }
            .padding(20)
            .frame(width: 314, height: Self.pictureSide)
        }
    }

    @ViewBuilder private var picture: some View {
        if let image = NSImage(named: slate.imageName) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
        } else {
            ZStack {
                Rectangle().fill(.quaternary)
                Image(systemName: slate.symbol)
                    .font(.system(size: 72, weight: .light))
                    .foregroundStyle(.tertiary)
            }
        }
    }
}
