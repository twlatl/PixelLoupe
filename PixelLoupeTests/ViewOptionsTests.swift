import Foundation
import Testing
@testable import PixelLoupe

struct ViewOptionsTests {
    @Test func defaultsKeepTheGridAsItWas() {
        let options = GridViewOptions()
        #expect(options.headerHeight == 0)
        #expect(options.footerHeight == PhotoGridItem.footerHeight)
        #expect(options.extraHeight == PhotoGridItem.footerHeight)
        #expect(options.labelTint.fraction == 0.4)
        #expect(options.showsFlags && options.showsTooltips && options.tintsWithLabelColors)
        #expect(!options.showsIndexNumber && !options.showsTopLabel && !options.showsBottomLabel)
    }

    @Test func extrasTakeRoomOnlyWhileShown() {
        var options = GridViewOptions()
        options.showsIndexNumber = true
        #expect(options.headerHeight == 0, "the index number sits behind the picture")
        options.showsTopLabel = true
        options.showsBottomLabel = true
        #expect(options.extraHeight == options.headerHeight + options.footerHeight)
        #expect(options.headerHeight > 0 && options.bottomLabelHeight > 0)
        options.showsExtras = false
        #expect(options.extraHeight == 0)
        #expect(options.headerHeight == 0 && options.bottomLabelHeight == 0)
    }

    @Test func jCyclesCompactExpandedAndNoExtras() {
        let compact = GridViewOptions()
        let expanded = compact.cycled
        let bare = expanded.cycled
        #expect(expanded.isExpanded)
        #expect(!bare.showsExtras)
        #expect(bare.cycled == compact)
    }

    @Test func expandedCellsMakeRoomForTheirHeaderAndFooter() {
        var options = GridViewOptions()
        options.style = .expanded
        #expect(options.headerHeight == 42 && options.footerHeight == 28)
        #expect(!options.showsIndex)
        options.showsExpandedIndexNumber = true
        #expect(options.showsIndex && options.headerHeight == 42, "the index number sits behind the header")
        #expect(options.showsRating && options.showsColorSwatch && options.showsRotation)
        options.showsRatingFooter = false
        options.showsFlags = false
        options.showsHeaderLabels = false
        #expect(options.headerHeight == 0 && options.footerHeight == 6)
        #expect(!options.showsRating && !options.showsColorSwatch && !options.showsRotation)
    }

    @Test func savedOptionsSurviveUnknownAndMissingValues() throws {
        let data = Data(#"{"showsFlags": false, "topLabel": "somethingNewer", "showsTopLabel": true}"#.utf8)
        let options = try JSONDecoder().decode(GridViewOptions.self, from: data)
        #expect(!options.showsFlags)
        #expect(options.showsTopLabel)
        #expect(options.topLabel == GridViewOptions().topLabel)
        #expect(options.showsExtras)
    }

    @Test func iCyclesInfo1Info2AndOff() {
        let off = LoupeViewOptions()
        #expect(!off.showsOverlay && off.showsLoadingMessage)
        let first = off.cycled
        let second = first.cycled
        #expect(first.showsOverlay && first.fields == LoupeViewOptions.defaultInfo1)
        #expect(second.showsOverlay && second.fields == LoupeViewOptions.defaultInfo2)
        #expect(!second.cycled.showsOverlay)
    }

    @Test func theOverlayShowsBrieflyOnlyWhileItIsOff() {
        var options = LoupeViewOptions()
        options.showsInfo1Briefly = true
        #expect(options.showsBriefly)
        options.showsOverlay = true
        #expect(!options.showsBriefly)
    }

    @Test func everyFieldIsInThePopUpOnce() {
        let listed = PhotoLabelField.groups.flatMap { $0 }
        #expect(listed.count == PhotoLabelField.allCases.count)
        #expect(Set(listed) == Set(PhotoLabelField.allCases))
    }
}
