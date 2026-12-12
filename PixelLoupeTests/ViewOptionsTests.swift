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

    @Test func savedOptionsSurviveUnknownAndMissingValues() throws {
        let data = Data(#"{"showsFlags": false, "topLabel": "somethingNewer", "showsTopLabel": true}"#.utf8)
        let options = try JSONDecoder().decode(GridViewOptions.self, from: data)
        #expect(!options.showsFlags)
        #expect(options.showsTopLabel)
        #expect(options.topLabel == GridViewOptions().topLabel)
        #expect(options.showsExtras)
    }

    @Test func everyFieldIsInThePopUpOnce() {
        let listed = PhotoLabelField.groups.flatMap { $0 }
        #expect(listed.count == PhotoLabelField.allCases.count)
        #expect(Set(listed) == Set(PhotoLabelField.allCases))
    }
}
