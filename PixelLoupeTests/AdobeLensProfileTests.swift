import Foundation
import Testing
@testable import PixelLoupe

@Suite("Adobe lens profiles (.lcp)")
struct AdobeLensProfileTests {
    /// Adobe's own style: properties as attributes.
    static let attributeStyle = """
    <x:xmpmeta xmlns:x="adobe:ns:meta/">
     <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <rdf:Description rdf:about="" xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/"
        xmlns:stCamera="http://ns.adobe.com/photoshop/1.0/camera-profile">
       <photoshop:CameraProfiles>
        <rdf:Seq>
         <rdf:li>
          <rdf:Description stCamera:Make="SONY" stCamera:CameraRawProfile="True" stCamera:Lens="FE 24-105mm F4 G OSS"
           stCamera:LensPrettyName="Sony FE 24-105mm F4 G OSS" stCamera:ProfileName="Adobe (Sony FE 24-105mm F4 G OSS)"
           stCamera:SensorFormatFactor="1" stCamera:FocalLength="24" stCamera:FocusDistance="10000" stCamera:ApertureValue="4">
          <stCamera:PerspectiveModel stCamera:Version="2" stCamera:RadialDistortParam1="-0.12" stCamera:RadialDistortParam2="0.08"/>
          </rdf:Description>
         </rdf:li>
         <rdf:li>
          <rdf:Description stCamera:Make="SONY" stCamera:CameraRawProfile="True" stCamera:Lens="FE 24-105mm F4 G OSS"
           stCamera:LensPrettyName="Sony FE 24-105mm F4 G OSS" stCamera:ProfileName="Adobe (Sony FE 24-105mm F4 G OSS)"
           stCamera:SensorFormatFactor="1" stCamera:FocalLength="24" stCamera:FocusDistance="3" stCamera:ApertureValue="4">
          <stCamera:PerspectiveModel stCamera:Version="2" stCamera:RadialDistortParam1="-0.5">
           <stCamera:VignetteModel stCamera:FocalLengthX="0.7" stCamera:VignetteModelParam1="-1" stCamera:VignetteModelParam2="0.5"/>
          </stCamera:PerspectiveModel>
          </rdf:Description>
         </rdf:li>
        </rdf:Seq>
       </photoshop:CameraProfiles>
      </rdf:Description>
     </rdf:RDF>
    </x:xmpmeta>
    """

    /// Adobe Lens Profile Creator's style: properties as elements, with chromatic models.
    static let elementStyle = """
    <x:xmpmeta xmlns:x="adobe:ns:meta/">
       <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about="" xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/"
                xmlns:stCamera="http://ns.adobe.com/photoshop/1.0/camera-profile">
             <photoshop:CameraProfiles>
                <rdf:Seq>
                   <rdf:li rdf:parseType="Resource">
                      <stCamera:ProfileName>NIKON D700 - 85.0 mm f/1.8</stCamera:ProfileName>
                      <stCamera:Make>NIKON CORPORATION</stCamera:Make>
                      <stCamera:Model>NIKON D700</stCamera:Model>
                      <stCamera:Lens>85.0 mm f/1.8</stCamera:Lens>
                      <stCamera:ImageWidth>4284</stCamera:ImageWidth>
                      <stCamera:ImageLength>2856</stCamera:ImageLength>
                      <stCamera:FocalLength>85</stCamera:FocalLength>
                      <stCamera:ApertureValue>2</stCamera:ApertureValue>
                      <stCamera:LensPrettyName>Nikon 85.0 mm f/1.8</stCamera:LensPrettyName>
                      <stCamera:CameraRawProfile>True</stCamera:CameraRawProfile>
                      <stCamera:FocusDistance>4.5</stCamera:FocusDistance>
                      <stCamera:SensorFormatFactor>1</stCamera:SensorFormatFactor>
                      <stCamera:PerspectiveModel rdf:parseType="Resource">
                         <stCamera:FocalLengthX>2</stCamera:FocalLengthX>
                         <stCamera:RadialDistortParam1>0.1</stCamera:RadialDistortParam1>
                         <stCamera:RadialDistortParam2>-0.4</stCamera:RadialDistortParam2>
                         <stCamera:ChromaticGreenModel rdf:parseType="Resource">
                            <stCamera:FocalLengthX>2</stCamera:FocalLengthX>
                         </stCamera:ChromaticGreenModel>
                         <stCamera:ChromaticRedGreenModel rdf:parseType="Resource">
                            <stCamera:ScaleFactor>0.9999</stCamera:ScaleFactor>
                            <stCamera:RadialDistortParam1>0.01</stCamera:RadialDistortParam1>
                         </stCamera:ChromaticRedGreenModel>
                         <stCamera:ChromaticBlueGreenModel rdf:parseType="Resource">
                            <stCamera:ScaleFactor>1.0002</stCamera:ScaleFactor>
                         </stCamera:ChromaticBlueGreenModel>
                         <stCamera:VignetteModel rdf:parseType="Resource">
                            <stCamera:FocalLengthX>2</stCamera:FocalLengthX>
                            <stCamera:VignetteModelParam1>-8</stCamera:VignetteModelParam1>
                            <stCamera:VignetteModelParam2>40</stCamera:VignetteModelParam2>
                            <stCamera:VignetteModelParam3>-160</stCamera:VignetteModelParam3>
                         </stCamera:VignetteModel>
                      </stCamera:PerspectiveModel>
                   </rdf:li>
                </rdf:Seq>
             </photoshop:CameraProfiles>
          </rdf:Description>
       </rdf:RDF>
    </x:xmpmeta>
    """

    private func lens(_ xml: String) throws -> LensFunDatabase.Lens {
        let lenses = AdobeLensProfile.lenses(from: Data(xml.utf8))
        #expect(lenses.count == 1)
        return try #require(lenses.first)
    }

    @Test func readsAttributeStyleProfiles() throws {
        let lens = try lens(Self.attributeStyle)
        #expect(lens.maker == "Sony")
        #expect(lens.models == ["FE 24-105mm F4 G OSS", "Sony FE 24-105mm F4 G OSS"])
        #expect(lens.variantTitle == "Adobe (Sony FE 24-105mm F4 G OSS)")
        #expect(lens.origin == .adobe(profileName: "Adobe (Sony FE 24-105mm F4 G OSS)", cameraMake: "SONY", cameraModel: nil))
        #expect(lens.isImported && lens.cropFactor == 1 && lens.aspectRatio == 1.5)

        // The farthest-focused calibration gives the focal length's distortion. Without FocalLengthX the
        // focal length is 24 mm on a 36 mm frame; LensFun's radius is half the short side (12 mm), so
        // an LCP radius is 12/24 = 0.5 of LensFun's, and k3 is 0, so the conversion is exact.
        let distortion = try #require(lens.distortion.first)
        #expect(lens.distortion.count == 1 && distortion.focal == 24)
        let expected = [0, -0.12 * 0.25, 0, 1, 0.08 * 0.0625]
        for (value, wanted) in zip(distortion.coefficients, expected) { #expect(abs(value - wanted) < 1e-9) }

        // Vignetting: ApertureValue is APEX (Av 4 = f/4); the model's own FocalLengthX (0.7) sets the
        // scale, half the diagonal over the focal length.
        let vignetting = try #require(lens.vignetting.first)
        #expect(lens.vignetting.count == 1)
        #expect(abs(vignetting.aperture - 4) < 1e-9 && vignetting.distance == 1000)
        let s = (1 + 1.5 * 1.5).squareRoot() / (2 * 1.5 * 0.7)
        #expect(abs(vignetting.k[0] - -1 * s * s) < 1e-9)
        #expect(abs(vignetting.k[1] - 0.5 * pow(s, 4)) < 1e-9)
        #expect(vignetting.k[2] == 0)
    }

    @Test func readsElementStyleProfilesWithChromaticAberration() throws {
        let lens = try lens(Self.elementStyle)
        #expect(lens.maker == "Nikon" && lens.model == "85.0 mm f/1.8")
        #expect(lens.origin == .adobe(profileName: "NIKON D700 - 85.0 mm f/1.8", cameraMake: "NIKON CORPORATION", cameraModel: "NIKON D700"))
        #expect(abs(lens.aspectRatio - 1.5) < 1e-9)

        let tca = try #require(lens.tca.first)
        // Red: 0.9999 · (1 + 0.01·(r·s)²), s = 1 / (2 · 1.5 · 2); blue just scaled.
        let s = 1 / (2 * 1.5 * 2.0)
        #expect(abs(tca.red[0] - 0.9999 * 0.01 * s * s) < 1e-9)
        #expect(abs(tca.red[1]) < 1e-9 && abs(tca.red[2] - 0.9999) < 1e-9)
        #expect(abs(tca.blue[2] - 1.0002) < 1e-9 && abs(tca.blue[0]) < 1e-9)

        // The f/2 falloff at the corner: 1 + α1·r² + α2·r⁴ + α3·r⁶ with r the half diagonal over the
        // focal length, the same in LensFun's units.
        let vignetting = try #require(lens.vignetting.first)
        #expect(abs(vignetting.aperture - 2) < 1e-9)
        let r = (1 + 1.5 * 1.5).squareRoot() / (2 * 1.5 * 2)
        let lcp = 1 - 8 * r * r + 40 * pow(r, 4) - 160 * pow(r, 6)
        let lensFun = 1 + vignetting.k[0] + vignetting.k[1] + vignetting.k[2]
        #expect(abs(lcp - lensFun) < 1e-9)
    }

    @Test func fitsTheSixthOrderTerm() {
        // k3's r⁶ has no LensFun term: it's fitted onto the others out to the corner.
        let corner = (1 + 1.5 * 1.5).squareRoot()
        let f: (Double) -> Double = { r in 1 + 0.01 * pow(r, 6) }
        let c = AdobeLensProfile.leastSquares(f, powers: [3, 2, 1, 0, 4], upTo: corner)
        for i in 0...20 {
            let r = corner * Double(i) / 20
            let fitted = c[4] * pow(r, 4) + c[0] * pow(r, 3) + c[1] * r * r + c[2] * r + c[3]
            #expect(abs(fitted - f(r)) < 0.005)
        }
    }

    @Test func manualLensesWithoutAFocalLengthUseLensInfoOrFocalLengthX() throws {
        // Adobe's profiles for manual-focus lenses (NIKKOR 50mm f/1.8 AI) leave out FocalLength.
        let noFocal = Self.attributeStyle.replacingOccurrences(of: #"stCamera:FocalLength="24""#, with: "")
        let fromX = try lens(noFocal.replacingOccurrences(of: "stCamera:Version=\"2\"", with: #"stCamera:FocalLengthX="1.35""#))
        #expect(fromX.distortion.first?.focal == 49)
        let fromInfo = try lens(noFocal.replacingOccurrences(of: #"stCamera:Make="SONY""#, with: #"stCamera:Make="SONY" stCamera:LensInfo="500/10 500/10 18/10 18/10""#))
        #expect(fromInfo.distortion.first?.focal == 50)
    }

    @Test func rejectsFilesThatArentLensProfiles() {
        #expect(AdobeLensProfile.lenses(from: Data("not xml".utf8)).isEmpty)
        #expect(AdobeLensProfile.lenses(from: Data("<lensdatabase><lens/></lensdatabase>".utf8)).isEmpty)
        // A fisheye-only calibration has nothing PixelLoupe can apply.
        let fisheye = Self.attributeStyle.replacingOccurrences(of: "PerspectiveModel", with: "FisheyeModel")
        #expect(AdobeLensProfile.lenses(from: Data(fisheye.utf8)).isEmpty)
        #expect(AdobeLensProfile.read(Data(fisheye.utf8)).isFisheye)
        #expect(!AdobeLensProfile.read(Data("not xml".utf8)).isFisheye)
    }

    @Test func importedProfilesFitCamerasOfTheirMakeAndWinMatches() throws {
        let lensFun = """
        <lensdatabase>
            <camera><maker>Sony</maker><model>ILCE-7M4</model><mount>Sony E</mount><cropfactor>1</cropfactor></camera>
            <camera><maker>Canon</maker><model>Canon EOS R5</model><mount>Canon RF</mount><cropfactor>1</cropfactor></camera>
            <lens><maker>Sony</maker><model>FE 24-105mm F4 G OSS</model><mount>Sony E</mount><cropfactor>1</cropfactor>
                <calibration><distortion model="poly3" focal="24" k1="0.01"/></calibration></lens>
        </lensdatabase>
        """
        let database = LensFunDatabase.load([Data(lensFun.utf8)]).adding(AdobeLensProfile.lenses(from: Data(Self.attributeStyle.utf8)))
        let sony = database.camera(make: "SONY", model: "ILCE-7M4")
        #expect(database.lenses(for: sony).count == 2)
        #expect(database.lenses(for: database.camera(make: "Canon", model: "Canon EOS R5")).isEmpty)

        let match = try #require(database.match(make: "SONY", model: "ILCE-7M4", lens: "FE 24-105mm F4 G OSS"))
        #expect(match.isImported)

        // The panel's menus offer both calibrations of the lens, and know which is imported.
        let catalog = LensCatalog(lenses: database.lenses(for: sony))
        #expect(catalog.variants[LensCatalog.key("Sony", "FE 24-105mm F4 G OSS")] == ["LensFun (crop factor 1)", "Adobe (Sony FE 24-105mm F4 G OSS)"])
        let profile = LensFunDatabase.profile(for: match, cropFactor: 1, focalLength: 24, aperture: 4, distance: nil)
        #expect(catalog.isImported(profile))
        #expect(!profile.distortion.isEmpty && !profile.vignetting.isEmpty)
    }

    @Test func importsProfilesIntoTheLibrary() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "LCPImport-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "Source/Sony", directoryHint: .isDirectory)
        let library = root.appending(path: "Library", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data(Self.attributeStyle.utf8).write(to: source.appending(path: "Sony.lcp"))
        try Data(Self.elementStyle.utf8).write(to: root.appending(path: "Nikon.lcp"))
        try Data("junk".utf8).write(to: source.appending(path: "Broken.lcp"))
        try Data("ignored".utf8).write(to: source.appending(path: "Notes.txt"))

        // A folder is searched (subfolders too); a file is taken as it is.
        let result = try LensProfileLibrary.importProfiles(
            from: [root.appending(path: "Source", directoryHint: .isDirectory), root.appending(path: "Nikon.lcp")], into: library)
        #expect(Set(result.imported) == ["Sony.lcp", "Nikon.lcp"])
        #expect(result.rejected == ["Broken.lcp"] && result.fisheye.isEmpty && result.lensCount == 2)
        #expect(LensProfileLibrary.lenses(in: library).map(\.maker) == ["Nikon", "Sony"])
    }

    @MainActor @Test func importMessageNamesFisheyeLensesOnce() {
        let result = LensProfileLibrary.ImportResult(
            imported: Array(repeating: "x.lcp", count: 141),
            fisheye: ["NIKON D90 (Sigma DC 4.5mm f2.8 HSM).lcp", "NIKON D90 (Sigma DC 4.5mm f2.8 HSM) - RAW.lcp"])
        let message = DevelopViewController.lensImportMessage(result)
        #expect(message.text == "Some lens profiles weren't imported.")
        #expect(message.detail == "141 profiles were imported.\n\nFisheye profiles aren't supported yet; PixelLoupe corrects rectilinear lenses:\n• Sigma DC 4.5mm f2.8 HSM")
    }
}
