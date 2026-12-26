import CoreGraphics
import Foundation
import SQLite3
import Testing
@testable import Easel
@testable import Paintbrush

@Suite("Writing Pixelmator Pro documents")
struct PXDWriterTests {
    private let red = PXDPixels.bgra(0, 0, 255, width: 4, height: 4)
    private let blue = PXDPixels.bgra(255, 0, 0, width: 4, height: 4)

    /// A text layer on top, a painted red layer, and a placed blue picture
    /// at the bottom, in a 4×4 document.
    private func document(zipped: Bool = true, extra: [PXDBuilder.LayerSpec] = []) throws -> FileWrapper {
        let png = try ImageCodec.encode(TestImages.solid(RGBAColor(red: 0, green: 0, blue: 1), width: 4, height: 4), as: .png)
        return try PXDBuilder(canvas: (4, 4), layers: [
            .init(identifier: "TEXT", index: 0, type: 2, name: "Title", position: CGPoint(x: 2, y: 2),
                  size: CGSize(width: 4, height: 1)),
            .init(identifier: "RED", index: 1, type: 1, name: "Red", position: CGPoint(x: 2, y: 2),
                  size: CGSize(width: 4, height: 4), pixels: red),
            .init(identifier: "BLUE", index: 2, type: 1, name: "Blue", position: CGPoint(x: 2, y: 2),
                  size: CGSize(width: 4, height: 4), original: png),
        ] + extra, zipped: zipped).build()
    }

    private func layer(_ composition: Composition, _ name: String) throws -> Layer {
        try #require(composition.layers.first { $0.name == name })
    }

    private func entries(_ wrapper: FileWrapper) throws -> [String: ZipArchive.Entry] {
        let raw = try ZipArchive.rawEntries(in: try #require(wrapper.regularFileContents))
        return Dictionary(uniqueKeysWithValues: raw.map { ($0.name, $0) })
    }

    /// The layer table, top first under each parent.
    private func rows(_ wrapper: FileWrapper) throws -> [(identifier: String, parent: String?, index: Int, type: Int)] {
        let metadata: Data
        if wrapper.isDirectory {
            metadata = try #require(wrapper.fileWrappers?["metadata.info"]?.regularFileContents)
        } else {
            metadata = try #require(try entries(wrapper)["metadata.info"]?.contents())
        }
        let database = try PXDFormat.Database(data: metadata)
        return database.layers()
            .sorted { ($0.parent ?? "", $0.index) < ($1.parent ?? "", $1.index) }
            .map { ($0.identifier, $0.parent, $0.index, $0.type) }
    }

    private func info(_ wrapper: FileWrapper, _ identifier: String) throws -> [String: [UInt8]] {
        let metadata = try #require(try entries(wrapper)["metadata.info"]?.contents())
        let database = try PXDFormat.Database(data: metadata)
        let row = try #require(database.layers().first { $0.identifier == identifier })
        return database.info(for: row.id)
    }

    @Test func editAttributedStringWithoutDroppingArchiveReferences() throws {
        let text = NSMutableAttributedString(string: "First")
        let data = try NSKeyedArchiver.archivedData(withRootObject: text, requiringSecureCoding: true)
        let json = try JSONSerialization.data(withJSONObject: [
            "version": 1, "versionSpecifiContainer": ["stringNSCodingData": data.base64EncodedString()],
        ] as [String: Any])
        let original = try PXDBuilder(canvas: (160, 60), layers: [
            .init(identifier: "TITLE", index: 0, type: 2, name: "Title", position: CGPoint(x: 80, y: 30),
                  size: CGSize(width: 100, height: 24), info: ["text-stringData": Array(json)]),
        ], zipped: true).build()
        var picture = try PXDReader.composition(from: original)
        var edited = try #require(picture.layers.first?.text)
        #expect(edited.string == "First")
        edited.string = "東京 🌸"
        picture.layers[0].text = edited
        picture.layers[0].image = LayerImage(TextRenderer.render(edited))
        let saved = try PXDWriter.fileWrapper(for: picture, original: original)
        let bytes = try #require(try info(saved, "TITLE")["text-stringData"])
        let root = try #require(try JSONSerialization.jsonObject(with: Data(bytes)) as? [String: Any])
        let fields = try #require(root["versionSpecifiContainer"] as? [String: String])
        let archive = try #require(Data(base64Encoded: fields["stringNSCodingData"] ?? ""))
        let decoded = try NSKeyedUnarchiver.unarchivedObject(ofClass: NSAttributedString.self, from: archive)
        #expect(decoded?.string == edited.string)
        #expect(archive.range(of: Data("First".utf8)) == nil)
        #expect(archive.range(of: Data("First".utf16.flatMap { [0, UInt8($0)] })) == nil)
    }

    @Test func attributedRunsKeepUnknownAttributesWhenTypingBeforeEmoji() throws {
        let prefix = String(repeating: "A", count: 130)
        let text = NSMutableAttributedString(string: prefix + "🌸Z")
        let key = NSAttributedString.Key("Unrecognized")
        text.addAttribute(key, value: "Keep", range: NSRange(location: 130, length: 2))
        let data = try NSKeyedArchiver.archivedData(withRootObject: text, requiringSecureCoding: true)
        let json = try JSONSerialization.data(withJSONObject: [
            "version": 1, "versionSpecifiContainer": ["stringNSCodingData": data.base64EncodedString()],
        ] as [String: Any])
        let info = PXDFormat.Info(values: [PXDText.key: Array(json)])
        let original = try #require(PXDText(info))
        var edited = original.content
        edited.setString("東京" + text.string)
        let bytes = try #require(try original.updated(edited, info: info))
        let root = try #require(try JSONSerialization.jsonObject(with: Data(bytes)) as? [String: Any])
        let fields = try #require(root["versionSpecifiContainer"] as? [String: String])
        let archive = try #require(Data(base64Encoded: fields["stringNSCodingData"] ?? ""))
        let decoded = try #require(try NSKeyedUnarchiver.unarchivedObject(ofClass: NSAttributedString.self, from: archive))
        #expect(decoded.string == edited.string)
        var range = NSRange()
        #expect(decoded.attribute(key, at: 132, effectiveRange: &range) as? String == "Keep")
        #expect(range == NSRange(location: 132, length: 2))
        #expect(decoded.attribute(key, at: 134, effectiveRange: nil) == nil)
        edited.setString("")
        let cleared = try #require(try original.updated(edited, info: info))
        let reopened = try #require(PXDText(PXDFormat.Info(values: [PXDText.key: cleared])))
        #expect(reopened.content.string.isEmpty)
        #expect(reopened.content.runs == nil)
    }

    @Test func promotedAttributeArrayOpensInFoundation() throws {
        let text = NSMutableAttributedString(string: "12345678", attributes: [NSAttributedString.Key("Label"): "Sample"])
        let data = try NSKeyedArchiver.archivedData(withRootObject: text, requiringSecureCoding: true)
        var graph = try #require(PXDKeyedArchive(data))
        let id = try #require(graph.reference(1, "NSAttributes"))
        let duplicate = try graph.copy(id)
        let array = try graph.array([id, duplicate])
        let range = try graph.copy(id)
        try graph.data(Data([4, 0, 4, 1]), at: range, key: nil)
        try graph.link(array, at: 1, key: "NSAttributes")
        try graph.link(range, at: 1, key: "NSAttributeInfo")
        let decoded = try #require(try NSKeyedUnarchiver.unarchivedObject(ofClass: NSAttributedString.self, from: graph.encoded()))
        #expect(decoded.isEqual(to: text))
    }

    @Test func compoundGradientKeepsInnerCurvesAndOffsets() throws {
        let source = try document()
        var original = try PXDReader.composition(from: source)
        func rect(_ a: Int, _ b: Int) -> [VectorNode] {
            [(a, a), (b, a), (b, b), (a, b)].map { VectorNode(point: CGPoint(x: $0.0, y: $0.1)) }
        }
        var inner = Array(rect(1, 3).reversed())
        inner[0].controlIn = CGPoint(x: 0.5, y: 2.5)
        inner[3].controlOut = CGPoint(x: 0.5, y: 1.5)
        var path = VectorPath(nodes: rect(0, 4), isClosed: true, extraContours: [inner],
                              fill: .white, fillGradient: .fading(.white), gradientAngle: 0, strokeWidth: 0)
        path.gradientPlacement = .init(start: CGPoint(x: -0.5, y: 0.25), end: CGPoint(x: 1.5, y: 0.25))
        original.layers.append(.vector([path], name: "Ring"))
        let first = try PXDWriter.fileWrapper(for: original, original: source)
        var copy = try PXDReader.composition(from: first)
        let index = try #require(copy.layers.firstIndex { $0.name == "Ring" })
        var vector = try #require(copy.layers[index].vector)
        let expected = try #require(original.layers.last?.vector?.paths.first)
        #expect(vector.paths[0].extraContours == expected.extraContours)
        let line = vector.paths[0].gradientLine
        let target = expected.gradientLine
        #expect(hypot(line.start.x - target.start.x, line.start.y - target.start.y) < 1e-10)
        #expect(hypot(line.end.x - target.end.x, line.end.y - target.end.y) < 1e-10)
        #expect(vector.paths[0].fillGradient == expected.fillGradient)
        vector.paths[0].extraContours?[0][0].point.x += 0.5
        vector.paths[0].gradientPlacement = .init(start: CGPoint(x: 0.25, y: 0.5), end: CGPoint(x: 0.75, y: 0.5))
        copy.layers[index].setVector(vector)
        let second = try PXDWriter.fileWrapper(for: copy, original: first)
        let reopened = try PXDReader.composition(from: second)
        let result = try #require(reopened.layers.first { $0.name == "Ring" }?.vector?.paths.first)
        #expect(result.extraContours == vector.paths[0].extraContours)
        #expect(result.gradientPlacement == vector.paths[0].gradientPlacement)
    }

    @Test func newShapeStaysEditableAndPreservesOtherRows() throws {
        let original = try document()
        var picture = try PXDReader.composition(from: original)
        let path = VectorPath(nodes: [
            VectorNode(point: .zero),
            VectorNode(point: CGPoint(x: 4, y: 0)),
            VectorNode(point: CGPoint(x: 0, y: 4)),
        ], isClosed: true, fill: .white, fillGradient: .fading(.white), gradientAngle: 0, strokeWidth: 0)
        picture.layers.append(.vector([path], name: "Triangle"))
        let first = try PXDWriter.fileWrapper(for: picture, original: original)
        let row = try #require(try rows(first).first { $0.type == 3 })
        var copy = try PXDReader.composition(from: first)
        let index = try #require(copy.layers.firstIndex { $0.name == "Triangle" })
        let vector = try #require(copy.layers[index].vector)
        #expect(vector.paths.first?.nodes == picture.layers.last?.vector?.paths.first?.nodes)
        #expect(vector.paths.first?.fillGradient == path.fillGradient)
        copy.layers[index].opacity = 0.25
        let saved = try PXDWriter.fileWrapper(for: copy, original: first)
        let before = try info(first, row.identifier)
        let after = try info(saved, row.identifier)
        #expect(before["shape-shapeData"] == after["shape-shapeData"])
        #expect(before["styles-data"] == after["styles-data"])
        let text = try info(original, "TEXT")
        #expect(try info(saved, "TEXT") == text)
    }

    @Test func unchangedDocumentsAreLeftAsTheyWere() throws {
        let original = try document()
        let composition = try PXDReader.composition(from: original)
        let written = try PXDWriter.fileWrapper(for: composition, original: original)
        #expect(written.regularFileContents == original.regularFileContents)
    }

    /// Painting one layer rewrites only that layer's pixels, the database
    /// and the previews; every other file is copied byte for byte.
    @Test func paintingOneLayerRewritesOnlyIt() throws {
        let original = try document()
        var composition = try PXDReader.composition(from: original)
        let index = try #require(composition.layers.firstIndex { $0.name == "Red" })
        composition.layers[index].image = LayerImage(TestImages.solid(RGBAColor(red: 0, green: 1, blue: 0), width: 4, height: 4))
        let written = try PXDWriter.fileWrapper(for: composition, original: original)

        let before = try entries(original)
        let after = try entries(written)
        #expect(Set(before.keys) == Set(after.keys))
        for (name, entry) in before where !["metadata.info", "data/RED", "QuickLook/Thumbnail.png"].contains(name) {
            #expect(after[name] == entry, "\(name)")
        }
        #expect(after["data/RED"] != before["data/RED"])
        // Still a painted buffer, in the same format.
        let redEntry = try #require(after["data/RED"])
        let buffer = try #require(PXDFormat.BitmapBuffer(try redEntry.contents()))
        #expect(buffer.channels == 4)
        #expect(buffer.compression == PXDFormat.BitmapBuffer.deflate)

        let reread = try PXDReader.composition(from: written)
        #expect(reread.layers.map(\.name) == composition.layers.map(\.name))
        let green = try layer(reread, "Red")
        let pixels = try #require(Bitmap.pixels(of: green.image.cgImage)).color(x: 2, y: 2)
        // sRGB green, as Display P3 shows it.
        #expect(pixels.green > 240 && pixels.red < 130 && pixels.blue < 100, "\(pixels)")
        #expect(TestImages.isRed(try layer(reread, "Blue").image.cgImage, x: 1, y: 1) == false)
    }

    @Test func settingsAreWrittenBack() throws {
        let original = try document()
        var composition = try PXDReader.composition(from: original)
        let index = try #require(composition.layers.firstIndex { $0.name == "Blue" })
        composition.layers[index].name = "Sky"
        composition.layers[index].opacity = 0.25
        composition.layers[index].isVisible = false
        composition.layers[index].blendMode = .screen
        composition.layers[index].transform = LayerTransform(position: CGPoint(x: 1, y: 3), scaleX: 0.5, scaleY: 0.5, rotation: -.pi / 2)
        let written = try PXDWriter.fileWrapper(for: composition, original: original)
        // Placed pictures that were only moved keep their file.
        #expect(try entries(written)["data/BLUE-OriginalContentSource"] == entries(original)["data/BLUE-OriginalContentSource"])

        let sky = try layer(try PXDReader.composition(from: written), "Sky")
        #expect(abs(sky.opacity - 0.25) < 0.001)
        #expect(!sky.isVisible)
        #expect(sky.blendMode == .screen)
        #expect(abs(sky.transform.position.x - 1) < 0.001 && abs(sky.transform.position.y - 3) < 0.001)
        #expect(abs(sky.transform.scaleX - 0.5) < 0.001)
        #expect(abs(sky.transform.rotation + .pi / 2) < 0.001)
    }

    @Test func fillOpacityIsDrawnIntoThePixels() throws {
        let original = try document()
        var composition = try PXDReader.composition(from: original)
        let index = try #require(composition.layers.firstIndex { $0.name == "Red" })
        composition.layers[index].fillOpacity = 0.5
        let written = try PXDWriter.fileWrapper(for: composition, original: original)

        let red = try layer(try PXDReader.composition(from: written), "Red")
        let alpha = try #require(Bitmap.pixels(of: red.image.cgImage)).color(x: 2, y: 2).alpha
        #expect(alpha > 110 && alpha < 145, "\(alpha)")
    }

    /// Pixelmator keeps a lock and a clipping mask as bits of the flags,
    /// which come in and go back with the rest.
    @Test func locksAndClippingAreWrittenBack() throws {
        let original = try document()
        var composition = try PXDReader.composition(from: original)
        #expect(composition.layers.allSatisfy { !$0.isLocked && !$0.isClipped })
        let red = try #require(composition.layers.firstIndex { $0.name == "Red" })
        composition.layers[red].isClipped = true
        let blue = try #require(composition.layers.firstIndex { $0.name == "Blue" })
        composition.layers[blue].isLocked = true
        var group = LayerGroup(name: "Folder")
        group.isLocked = true
        composition.groups.append(group)
        composition.layers[blue].groupID = group.id
        composition.normalizeGroups()
        let written = try PXDWriter.fileWrapper(for: composition, original: original)

        let reread = try PXDReader.composition(from: written)
        #expect(try layer(reread, "Red").isClipped)
        #expect(try !layer(reread, "Red").isLocked)
        #expect(try layer(reread, "Blue").isLocked)
        #expect(try !layer(reread, "Blue").isClipped)
        #expect(reread.groups.first?.isLocked == true)

        // And off again.
        var unlocked = reread
        for index in unlocked.layers.indices {
            unlocked.layers[index].isLocked = false
            unlocked.layers[index].isClipped = false
        }
        let again = try PXDReader.composition(from: try PXDWriter.fileWrapper(for: unlocked, original: written))
        #expect(again.layers.allSatisfy { !$0.isLocked && !$0.isClipped })
    }

    /// An adjustment layer goes in as a colour adjustments layer with
    /// Pixelmator's like control set, and comes back as it was.
    @Test func adjustmentLayersAreWrittenBack() throws {
        let original = try document()
        var composition = try PXDReader.composition(from: original)
        var adjustment = composition.adjustmentLayer(.saturation)
        adjustment.adjustment?.amount = -0.4
        adjustment.isClipped = true
        composition.layers.append(adjustment)
        let once = try PXDWriter.fileWrapper(for: composition, original: original)
        let table = try rows(once)
        #expect(table.first { $0.identifier == adjustment.id.uuidString }?.type == PXDFormat.adjustmentsLayer)
        let json = try #require(try info(once, adjustment.id.uuidString)[PXDAdjustments.key])
        let settings = try #require(try JSONSerialization.jsonObject(with: Data(json)) as? [Any])
        let hueSaturation = try #require(((settings[1] as? [String: Any])?["hS"] as? [Any])?[1] as? [String: Any])
        #expect((hueSaturation["s"] as? Double) == -0.4)
        #expect((hueSaturation["E"] as? Int) == 1)

        let reread = try PXDReader.composition(from: once)
        let back = try #require(reread.layers.first { $0.isAdjustment })
        #expect(back.adjustment == adjustment.adjustment)
        #expect(back.isClipped)
        #expect(back.pixelmator?.identifier == adjustment.id.uuidString)
        // Saving again changes nothing, and adds no second row or mask.
        let twice = try PXDWriter.fileWrapper(for: reread, original: once)
        #expect(twice.regularFileContents == once.regularFileContents)

        // A changed setting goes back in its row; a removed layer leaves.
        var changed = reread
        let index = try #require(changed.layers.firstIndex { $0.isAdjustment })
        changed.layers[index].adjustment?.amount = 0.3
        let edited = try PXDReader.composition(from: try PXDWriter.fileWrapper(for: changed, original: once))
        #expect(edited.layers.first { $0.isAdjustment }?.adjustment?.amount == 0.3)
        changed.layers.remove(at: index)
        #expect(try rows(try PXDWriter.fileWrapper(for: changed, original: once)).allSatisfy { $0.type != PXDFormat.adjustmentsLayer })
    }

    /// Filters Pixelmator has no control like go as the pixels they make
    /// of the layers beneath, so the picture stays as it was.
    @Test func adjustmentsPixelmatorHasNothingLikeAreWrittenAsPixels() throws {
        let original = try document()
        var composition = try PXDReader.composition(from: original)
        var adjustment = composition.adjustmentLayer(.gradientMap)
        adjustment.opacity = 0.5
        composition.layers.append(adjustment)
        #expect(PXDAdjustments.section(for: try #require(adjustment.adjustment)) == nil)
        let written = try PXDWriter.fileWrapper(for: composition, original: original)
        let table = try rows(written)
        #expect(table.allSatisfy { $0.type != PXDFormat.adjustmentsLayer })
        #expect(table.first { $0.identifier == adjustment.id.uuidString }?.type == PXDFormat.pixelLayer)
        #expect(table.filter { $0.parent == adjustment.id.uuidString }.isEmpty)

        let reread = try PXDReader.composition(from: written)
        let flat = try layer(reread, adjustment.name)
        #expect(!flat.isAdjustment)
        #expect(abs(flat.opacity - 0.5) < 0.001)
        let before = TestImages.pixel(CompositionRenderer.render(composition), x: 1, y: 1)
        let after = TestImages.pixel(CompositionRenderer.render(reread), x: 1, y: 1)
        #expect(abs(before.red - after.red) < 3 && abs(before.green - after.green) < 3 && abs(before.blue - after.blue) < 3)
        #expect(abs(before.red - TestImages.pixel(CompositionRenderer.render(try PXDReader.composition(from: original)), x: 1, y: 1).red) > 20)

        // One Pixelmator had a control for, changed to one it has not,
        // leaves its row for the pixels.
        var supported = try PXDReader.composition(from: original)
        supported.layers.append(supported.adjustmentLayer(.saturation))
        let once = try PXDWriter.fileWrapper(for: supported, original: original)
        var changed = try PXDReader.composition(from: once)
        let index = try #require(changed.layers.firstIndex { $0.isAdjustment })
        changed.layers[index].adjustment = LayerFilter(kind: .gradientMap)
        let twice = try rows(try PXDWriter.fileWrapper(for: changed, original: once))
        #expect(twice.allSatisfy { $0.type != PXDFormat.adjustmentsLayer })
        #expect(twice.filter { $0.parent == nil }.count == 4)
    }

    /// Colour adjustments layers Pixelmator made come in when they amount
    /// to one filter of Easel's, and the rest stay unread.
    @Test func pixelmatorAdjustmentLayersComeIn() throws {
        var index = 2
        func adjustments(_ json: String) -> PXDBuilder.LayerSpec {
            index += 1
            return .init(identifier: UUID().uuidString, index: index, type: PXDFormat.adjustmentsLayer, name: "Adjust", position: .zero,
                  size: .zero, info: [PXDAdjustments.key: Array(json.utf8)])
        }
        let exposure = adjustments(#"[3,{"l":[1,{"E":1,"V":1,"e":1.5,"b":0,"c":0,"h":0,"s":0,"B":0,"A":0,"C":0,"T":0}],"i":[1,{"E":0,"V":1,"i":1}],"av":1}]"#)
        let two = adjustments(#"[3,{"l":[1,{"E":1,"V":1,"e":1.5,"b":0.2}],"av":1}]"#)
        let warmth = adjustments(#"[3,{"w":[1,{"E":1,"V":1,"t":0.3,"T":0}],"av":1}]"#)
        let original = try document(extra: [exposure, two, warmth])
        let composition = try PXDReader.composition(from: original)
        let read = composition.layers.filter(\.isAdjustment)
        #expect(read.count == 1)
        #expect(read.first?.adjustment?.kind == .exposure)
        #expect(read.first?.adjustment?.value(0) == 1.5)
        #expect(read.first?.pixelmator?.identifier == exposure.identifier)
        // Read as it was, it goes back as it was.
        #expect(try PXDWriter.fileWrapper(for: composition, original: original).regularFileContents == original.regularFileContents)
    }

    @Test func eachControlComesBackAsItsFilter() throws {
        var filters: [LayerFilter] = []
        for kind in [LayerFilter.Kind.invert, .blackAndWhite, .sepia, .saturation, .brightness, .contrast] {
            var filter = LayerFilter(kind: kind)
            if kind != .invert { filter.amount = 0.35 }
            filters.append(filter)
        }
        var exposure = LayerFilter(kind: .exposure)
        exposure.setValue(-1.25, at: 0)
        var vibrance = LayerFilter(kind: .vibrance)
        vibrance.setValue(40, at: 0)
        filters += [exposure, vibrance]
        for filter in filters {
            let json = try #require(PXDAdjustments.json(for: filter))
            // From Pixelmator's settings alone, then with Easel's kept.
            let read = try #require(PXDAdjustments.filter(json: json), "\(filter.kind)")
            #expect(read.kind == filter.kind)
            #expect(read.amount == filter.amount || filter.kind == .exposure || filter.kind == .vibrance)
            #expect(read.value(0) == filter.value(0))
            #expect(PXDAdjustments.filter(json: json, kept: PXDAdjustments.kept(filter, json: json)) == filter)
        }
    }

    /// The text layer's place, scale and angle, in Pixelmator's points.
    private func textPlacement(_ wrapper: FileWrapper) throws -> (position: CGPoint, scale: CGPoint, angle: Double) {
        let values = PXDFormat.Info(values: try info(wrapper, "TEXT"))
        return (try #require(values.position), values.scale, values.angle)
    }

    /// Text Easel did not read moves as the canvas moved the layers, once:
    /// saving again does not move it twice.
    @Test func unreadLayersFollowTheCanvas() throws {
        let original = try document()
        var composition = try PXDReader.composition(from: original)
        // Grown to the right and down, the top left staying put: the text,
        // measured up from the bottom, rises by the two rows added.
        composition.resize(to: CGSize(width: 6, height: 6), mode: .anchor, anchor: .zero)
        let grown = try PXDWriter.fileWrapper(for: composition, original: original)
        #expect(try textPlacement(grown).position == CGPoint(x: 2, y: 4))
        #expect(try PXDWriter.fileWrapper(for: composition, original: grown).regularFileContents == grown.regularFileContents)
        // Read again, nothing has moved since.
        #expect(try PXDReader.composition(from: grown).canvasChange == composition.canvasChange)

        // Doubled and flipped across: text is moved and scaled, but as in
        // Pixelmator, not mirrored.
        composition.resizeImage(to: CGSize(width: 12, height: 12))
        composition.flip(horizontal: true)
        let flipped = try PXDWriter.fileWrapper(for: composition, original: grown)
        let placement = try textPlacement(flipped)
        #expect(placement.position == CGPoint(x: 8, y: 8))
        #expect(placement.scale == CGPoint(x: 2, y: 2))

        // A quarter turn clockwise: the text turns with it.
        composition.rotate(clockwise: true)
        let turned = try textPlacement(try PXDWriter.fileWrapper(for: composition, original: flipped))
        #expect(abs(turned.angle - 90) < 1e-9 || abs(turned.angle - 270) < 1e-9)
    }

    /// A text layer Easel did not read keeps its row, and stays just above
    /// the layer it was above when the others are reordered.
    @Test func unreadLayersStayWhereTheyWere() throws {
        let original = try document()
        var composition = try PXDReader.composition(from: original)
        composition.layers.removeAll { $0.pixelmator?.isPreview == true }
        composition.layers.reverse()
        let written = try PXDWriter.fileWrapper(for: composition, original: original)
        let table = try rows(written)
        #expect(table.filter { $0.parent == nil }.map(\.identifier) == ["BLUE", "TEXT", "RED"])
    }

    @Test func deletedLayersLeaveTheDocument() throws {
        let original = try document()
        var composition = try PXDReader.composition(from: original)
        composition.layers.removeAll { $0.name == "Red" }
        let written = try PXDWriter.fileWrapper(for: composition, original: original)
        #expect(try entries(written)["data/RED"] == nil)
        #expect(try rows(written).map(\.identifier) == ["TEXT", "BLUE"])
        #expect(try PXDReader.composition(from: written).layers.contains { $0.name == "Red" } == false)
    }

    /// A new layer goes in as a placed picture, and saving again finds it
    /// rather than adding it twice.
    @Test func newLayersAreAddedOnce() throws {
        let original = try document()
        var composition = try PXDReader.composition(from: original)
        var added = composition.emptyLayer(named: "New")
        added.image = LayerImage(TestImages.solid(RGBAColor(red: 0, green: 1, blue: 0), width: 4, height: 4))
        composition.layers.append(added)
        let once = try PXDWriter.fileWrapper(for: composition, original: original)
        let twice = try PXDWriter.fileWrapper(for: composition, original: once)
        let table = try rows(twice)
        #expect(table.filter { $0.parent == nil }.map(\.identifier) == [added.id.uuidString, "TEXT", "RED", "BLUE"])
        #expect(try entries(twice)["data/\(added.id.uuidString)-OriginalContentSource"] != nil)
        let reread = try layer(try PXDReader.composition(from: twice), "New")
        #expect(reread.pixelmator?.identifier == added.id.uuidString)
        #expect(reread.transform.position == CGPoint(x: 2, y: 2))
    }

    /// Turning or flipping the canvas moves a warp group's stand-in with
    /// everything else, and the group is kept, its patch moved the same way.
    @Test func warpGroupsFollowTheCanvas() throws {
        let original = try PXDBuilder.warpedDocument(zipped: true)
        var composition = try PXDReader.composition(from: original)
        composition.flip(horizontal: true)
        composition.rotate(clockwise: true)
        let written = try PXDWriter.fileWrapper(for: composition, original: original)
        #expect(try rows(written).map(\.identifier).sorted() == ["INSIDE", "UNDER", "WARP", "WARPMASK"])
        let json = try #require(PXDFormat.Info(values: try info(written, "WARP"))[PXDFormat.Warp.key])
        let warp = try #require(PXDFormat.Warp(json: json))
        // Flipped across, then a quarter turn clockwise: (x, y) up from the
        // bottom left goes to (y, x).
        #expect(abs(warp.a.x - 10) < 1e-9 && abs(warp.a.y - 10) < 1e-9)
        #expect(abs(warp.b.x - 10) < 1e-9 && abs(warp.b.y - 30) < 1e-9)
        #expect(abs(warp.mesh[3].x - 10) < 1e-9 && abs(warp.mesh[3].y - 40) < 1e-9)

        let reread = try PXDReader.composition(from: written)
        #expect(try layer(reread, "Warped").pixelmator?.standIn != nil)
        let expected = try #require(Bitmap.pixels(of: CompositionRenderer.render(composition)))
        let actual = try #require(Bitmap.pixels(of: CompositionRenderer.render(reread)))
        for (x, y) in [(13, 25), (27, 25), (13, 15), (27, 15), (20, 35), (20, 5)] {
            let a = expected.color(x: x, y: y), b = actual.color(x: x, y: y)
            #expect(abs(a.alpha - b.alpha) < 8 && abs(a.red - b.red) < 8 && abs(a.blue - b.blue) < 8, "\(x), \(y): \(a) \(b)")
        }
    }

    @Test func warpGroupsSurvivePerspectiveCrop() throws {
        let original = try PXDBuilder.warpedDocument(zipped: true)
        var composition = try PXDReader.composition(from: original)
        let quad = [
            CGPoint(x: 4, y: 2),
            CGPoint(x: 38, y: 6),
            CGPoint(x: 36, y: 38),
            CGPoint(x: 2, y: 34),
        ]
        composition.perspectiveCrop(to: quad)
        #expect(!composition.canvasChange.isAffine)
        #expect(composition.canvasChange.canMapPoints)

        let written = try PXDWriter.fileWrapper(for: composition, original: original)
        #expect(try rows(written).map(\.identifier).sorted() == ["INSIDE", "UNDER", "WARP", "WARPMASK"])

        let json = try #require(PXDFormat.Info(values: try info(written, "WARP"))[PXDFormat.Warp.key])
        let warp = try #require(PXDFormat.Warp(json: json))
        let expectedBottomLeft = try #require(composition.canvasChange.map(CGPoint(x: 20, y: 30)))
        #expect(abs(warp.mesh[0].x - expectedBottomLeft.x) < 1e-6)
        #expect(abs(warp.mesh[0].y - (composition.size.height - expectedBottomLeft.y)) < 1e-6)

        let reread = try PXDReader.composition(from: written)
        #expect(try layer(reread, "Warped").pixelmator?.standIn != nil)
        let expected = try #require(Bitmap.pixels(of: CompositionRenderer.render(composition)))
        let actual = try #require(Bitmap.pixels(of: CompositionRenderer.render(reread)))
        let midX = Int(composition.size.width * 0.6), midY = Int(composition.size.height * 0.4)
        let a = expected.color(x: midX, y: midY), b = actual.color(x: midX, y: midY)
        #expect(abs(a.alpha - b.alpha) < 20 && abs(a.red - b.red) < 20 && abs(a.blue - b.blue) < 20)
    }

    /// A red layer in a group masked to its left half.
    private func maskedGroupDocument() throws -> FileWrapper {
        try PXDBuilder(canvas: (4, 4), layers: [
            .init(identifier: "GROUP", index: 0, type: 4, name: "Group", position: CGPoint(x: 2, y: 2),
                  size: CGSize(width: 4, height: 4), blend: "pass"),
            .init(identifier: "RED", parent: "GROUP", index: 0, type: 1, name: "Red", position: CGPoint(x: 2, y: 2),
                  size: CGSize(width: 4, height: 4), pixels: red),
            .init(identifier: "GROUPMASK", parent: "GROUP", index: PXDFormat.maskIndex, type: 1, name: "Mask",
                  position: CGPoint(x: 1, y: 2), size: CGSize(width: 2, height: 4), isMask: true, maskBackground: 0,
                  pixels: .grey([UInt8](repeating: 255, count: 8), width: 2, height: 4)),
        ], zipped: true).build()
    }

    @Test func groupMasksAreKept() throws {
        let original = try maskedGroupDocument()
        var composition = try PXDReader.composition(from: original)
        composition.groups[0].name = "Renamed"
        let written = try PXDWriter.fileWrapper(for: composition, original: original)
        #expect(try rows(written).contains { $0.identifier == "GROUPMASK" && $0.parent == "GROUP" })
        #expect(try PXDReader.composition(from: written).groups.first?.mask != nil)
    }

    /// A group's mask changed in Easel is saved over the one it had; turned
    /// off, it stays; taken away, it goes.
    @Test func groupMasksAreWrittenBack() throws {
        let original = try maskedGroupDocument()
        var composition = try PXDReader.composition(from: original)
        #expect(TestImages.isRed(CompositionRenderer.render(composition), x: 0, y: 1))
        // Shows the right half instead.
        composition.groups[0].mask = GroupMask(
            image: LayerImage(TestImages.solid(.white, width: 2, height: 4)), transform: LayerTransform(position: CGPoint(x: 3, y: 2))
        )
        let changed = try PXDWriter.fileWrapper(for: composition, original: original)
        #expect(try rows(changed).filter { $0.parent == "GROUP" }.map(\.identifier) == ["RED", "GROUPMASK"])
        var reread = try PXDReader.composition(from: changed)
        let shown = CompositionRenderer.render(reread)
        #expect(TestImages.isClear(shown, x: 0, y: 1) && TestImages.isRed(shown, x: 3, y: 1))
        // Read again and left alone, nothing is written.
        #expect(try PXDWriter.fileWrapper(for: reread, original: changed).regularFileContents == changed.regularFileContents)

        reread.groups[0].mask?.isEnabled = false
        let disabled = try PXDWriter.fileWrapper(for: reread, original: changed)
        reread = try PXDReader.composition(from: disabled)
        #expect(reread.groups.first?.mask?.isEnabled == false)
        reread.groups[0].mask = nil
        let removed = try PXDWriter.fileWrapper(for: reread, original: disabled)
        #expect(try rows(removed).map(\.identifier) == ["GROUP", "RED"])
        #expect(try PXDReader.composition(from: removed).groups.first?.mask == nil)
    }

    @Test func newGroupsKeepTheirMasks() throws {
        let original = try document()
        var composition = try PXDReader.composition(from: original)
        var group = LayerGroup(name: "Folder")
        group.mask = GroupMask(
            image: LayerImage(TestImages.solid(.white, width: 2, height: 4)), transform: LayerTransform(position: CGPoint(x: 1, y: 2))
        )
        composition.groups.append(group)
        let index = try #require(composition.layers.firstIndex { $0.name == "Red" })
        composition.layers[index].groupID = group.id
        composition.normalizeGroups()
        let reread = try PXDReader.composition(from: try PXDWriter.fileWrapper(for: composition, original: original))
        let mask = try #require(reread.groups.first?.mask)
        let pixels = try #require(Bitmap.pixels(of: mask.canvasImage(size: reread.size)))
        #expect(pixels.color(x: 0, y: 1).alpha > 250)
        #expect(pixels.color(x: 3, y: 1).alpha < 5)
    }

    /// A warp group's stand-in left as it was read keeps the group, which
    /// takes only its settings; moved, it takes the group's place as a
    /// layer of its own; deleted, the group goes with it.
    @Test func warpGroupsStayUntilTheirStandInChanges() throws {
        let original = try PXDBuilder.warpedDocument(zipped: true)
        var composition = try PXDReader.composition(from: original)
        let index = try #require(composition.layers.firstIndex { $0.name == "Warped" })
        #expect(try PXDWriter.fileWrapper(for: composition, original: original) === original)

        composition.layers[index].name = "Halo"
        composition.layers[index].opacity = 0.5
        let renamed = try PXDWriter.fileWrapper(for: composition, original: original)
        #expect(try rows(renamed).map(\.identifier).sorted() == ["INSIDE", "UNDER", "WARP", "WARPMASK"])
        let group = PXDFormat.Info(values: try info(renamed, "WARP"))
        #expect(group.name == "Halo")
        #expect(abs(group.opacity - 0.5) < 0.001)
        #expect(group.blendTag == "pass")
        #expect(group[PXDFormat.Warp.key] == PXDFormat.Info(values: try info(original, "WARP"))[PXDFormat.Warp.key])
        #expect(try layer(try PXDReader.composition(from: renamed), "Halo").pixelmator?.standIn != nil)

        composition.layers[index].transform.position.x -= 5
        let moved = try PXDWriter.fileWrapper(for: composition, original: original)
        let identifiers = try rows(moved).map(\.identifier)
        #expect(!identifiers.contains("WARP") && !identifiers.contains("INSIDE") && !identifiers.contains("WARPMASK"))
        let flat = try layer(try PXDReader.composition(from: moved), "Halo")
        #expect(flat.pixelmator?.standIn == nil)
        #expect(flat.mask != nil)
        #expect(abs(flat.transform.position.x - composition.layers[index].transform.position.x) < 0.5)

        composition.layers.remove(at: index)
        let removed = try PXDWriter.fileWrapper(for: composition, original: original)
        #expect(try rows(removed).map(\.identifier) == ["UNDER"])
    }

    @Test func groupsAreWrittenBack() throws {
        let original = try document()
        var composition = try PXDReader.composition(from: original)
        var group = LayerGroup(name: "Folder", opacity: 0.5)
        group.isVisible = false
        group.blendMode = .multiply
        composition.groups.append(group)
        for index in composition.layers.indices where composition.layers[index].name != "Blue" {
            composition.layers[index].groupID = group.id
        }
        composition.normalizeGroups()
        let written = try PXDWriter.fileWrapper(for: composition, original: original)
        let table = try rows(written)
        #expect(table.filter { $0.parent == nil }.map(\.identifier) == [group.id.uuidString, "TEXT", "BLUE"])
        #expect(table.filter { $0.parent == group.id.uuidString }.map(\.identifier) == ["RED"])

        let reread = try PXDReader.composition(from: written)
        let folder = try #require(reread.groups.first)
        #expect(folder.name == "Folder")
        #expect(abs(folder.opacity - 0.5) < 0.001)
        #expect(!folder.isVisible)
        #expect(folder.blendMode == .multiply)
        #expect(try layer(reread, "Red").groupID == folder.id)
    }

    @Test func masksAreWrittenBack() throws {
        let original = try document()
        var composition = try PXDReader.composition(from: original)
        let index = try #require(composition.layers.firstIndex { $0.name == "Red" })
        // Shows the left half.
        let mask = Bitmap.render(size: CGSize(width: 4, height: 4)) { context in
            context.setFillColor(RGBAColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 4))
        }
        composition.layers[index].mask = LayerMask(image: LayerImage(mask))
        let added = try PXDWriter.fileWrapper(for: composition, original: original)
        var reread = try PXDReader.composition(from: added)
        let masked = try layer(reread, "Red")
        let maskImage = try #require(masked.mask).image.cgImage
        let pixels = try #require(Bitmap.pixels(of: maskImage))
        #expect(pixels.color(x: 0, y: 1).alpha > 250)
        #expect(pixels.color(x: 3, y: 1).alpha < 5)

        // Turned off, then taken away.
        let maskedIndex = try #require(reread.layers.firstIndex { $0.name == "Red" })
        reread.layers[maskedIndex].mask?.isEnabled = false
        let disabled = try PXDWriter.fileWrapper(for: reread, original: added)
        #expect(try layer(try PXDReader.composition(from: disabled), "Red").mask?.isEnabled == false)
        reread.layers[maskedIndex].mask = nil
        let removed = try PXDWriter.fileWrapper(for: reread, original: disabled)
        #expect(try layer(try PXDReader.composition(from: removed), "Red").mask == nil)
        #expect(try rows(removed).count == 3)
    }

    @Test func sixteenBitLayersStaySixteenBit() throws {
        let pixel: [UInt8] = [0xFF, 0xFF, 0, 0, 0, 0, 0xFF, 0xFF]
        let deep = PXDPixels(bytes: Array(Array(repeating: pixel, count: 16).joined()), width: 4, height: 4, bits: 16, compression: 4)
        let original = try PXDBuilder(canvas: (4, 4), layers: [
            .init(identifier: "DEEP", index: 0, type: 1, name: "Deep", position: CGPoint(x: 2, y: 2),
                  size: CGSize(width: 4, height: 4), pixels: deep),
        ], zipped: true).build()
        var composition = try PXDReader.composition(from: original)
        composition.layers[0].image = LayerImage(TestImages.solid(RGBAColor(red: 0, green: 0, blue: 1), width: 4, height: 4))
        let written = try PXDWriter.fileWrapper(for: composition, original: original)
        let deepEntry = try #require(try entries(written)["data/DEEP"])
        let buffer = try #require(PXDFormat.BitmapBuffer(try deepEntry.contents()))
        #expect(buffer.bits == 16)
        #expect(buffer.compression == PXDFormat.BitmapBuffer.lz4)
        let color = try #require(Bitmap.pixels(of: try PXDReader.composition(from: written).layers[0].image.cgImage))
            .color(x: 1, y: 1)
        #expect(color.blue > 240 && color.red < 5, "\(color)")
    }

    /// Package folders keep every file nothing changed.
    @Test func packagesAreWrittenBack() throws {
        let original = try document(zipped: false)
        var composition = try PXDReader.composition(from: original)
        let index = try #require(composition.layers.firstIndex { $0.name == "Red" })
        composition.layers[index].name = "Renamed"
        var added = composition.emptyLayer(named: "New")
        added.image = LayerImage(TestImages.solid(.white, width: 4, height: 4))
        composition.layers.append(added)
        let written = try PXDWriter.fileWrapper(for: composition, original: original)
        #expect(written.isDirectory)
        let data = try #require(written.fileWrappers?["data"]?.fileWrappers)
        #expect(data["RED"] === original.fileWrappers?["data"]?.fileWrappers?["RED"])
        #expect(data["\(added.id.uuidString)-OriginalContentSource"] != nil)
        let reread = try PXDReader.composition(from: written)
        #expect(reread.layers.contains { $0.name == "Renamed" })
        #expect(reread.layers.contains { $0.name == "New" })
    }

    @Test func canvasSizeIsWrittenBack() throws {
        let original = try document()
        var composition = try PXDReader.composition(from: original)
        composition.size = CGSize(width: 6, height: 5)
        let written = try PXDWriter.fileWrapper(for: composition, original: original)
        #expect(try PXDReader.composition(from: written).size == CGSize(width: 6, height: 5))
    }

    @Test func databaseWriteFailureAbortsSave() throws {
        func withTrigger(_ sql: String) throws -> FileWrapper {
            let parts = try PXDWriter.Parts(try document())
            let database = try PXDFormat.Database(data: try #require(parts.data(PXDFormat.databaseName)), writable: true)
            try database.execute(sql)
            parts.replace(PXDFormat.databaseName, with: try database.finish())
            return parts.write()
        }

        let failingMask = try withTrigger("CREATE TRIGGER fail_tiles BEFORE INSERT ON layer_tiles BEGIN SELECT RAISE(ABORT, 'fail'); END")
        var withMask = try PXDReader.composition(from: failingMask)
        let redIndex = try #require(withMask.layers.firstIndex { $0.name == "Red" })
        withMask.layers[redIndex].mask = .revealingAll(size: withMask.layers[redIndex].image.size)
        #expect(throws: PXDWriter.Failure.self) {
            _ = try PXDWriter.fileWrapper(for: withMask, original: failingMask)
        }

        let failingInfo = try withTrigger("CREATE TRIGGER fail_info BEFORE INSERT ON layer_info BEGIN SELECT RAISE(ABORT, 'fail'); END")
        var renamed = try PXDReader.composition(from: failingInfo)
        let index = try #require(renamed.layers.firstIndex { $0.name == "Red" })
        renamed.layers[index].name = "Crimson"
        #expect(throws: PXDWriter.Failure.self) {
            _ = try PXDWriter.fileWrapper(for: renamed, original: failingInfo)
        }
    }

    @Test func layersChangingTypeSaveAcrossConsecutiveSaves() throws {
        func rectangle(_ color: RGBAColor) -> VectorPath {
            VectorPath(nodes: [
                VectorNode(point: .zero),
                VectorNode(point: CGPoint(x: 4, y: 0)),
                VectorNode(point: CGPoint(x: 4, y: 4)),
                VectorNode(point: CGPoint(x: 0, y: 4)),
            ], isClosed: true, fill: color, strokeWidth: 0)
        }

        for zipped in [false, true] {
            let source = try document(zipped: zipped)

            var painted = try PXDReader.composition(from: source)
            var box = Layer.vector([rectangle(RGBAColor(red: 0, green: 1, blue: 0))], name: "Box")
            box.transform.position = CGPoint(x: 2, y: 2)
            painted.layers.append(box)
            let shapeSaved = try PXDWriter.fileWrapper(for: painted, original: source)
            let boxIndex = try #require(painted.layers.firstIndex { $0.id == box.id })
            painted.layers[boxIndex].vector = nil
            painted.layers[boxIndex].image = LayerImage(TestImages.solid(RGBAColor(red: 0, green: 0, blue: 1), width: 4, height: 4))
            let paintedSaved = try PXDWriter.fileWrapper(for: painted, original: shapeSaved)
            let reopenedPainted = try PXDReader.composition(from: paintedSaved)
            let paintedLayer = try layer(reopenedPainted, "Box")
            #expect(paintedLayer.vector == nil)
            #expect(TestImages.isBlue(CompositionRenderer.render(reopenedPainted), x: 2, y: 2))

            var styled = try PXDReader.composition(from: source)
            styled.layers.append(box)
            let styledFirst = try PXDWriter.fileWrapper(for: styled, original: source)
            let styledIndex = try #require(styled.layers.firstIndex { $0.id == box.id })
            styled.layers[styledIndex].filters = [LayerFilter(kind: .invert)]
            let filteredSaved = try PXDWriter.fileWrapper(for: styled, original: styledFirst)
            let reopenedFiltered = try PXDReader.composition(from: filteredSaved)
            #expect(try layer(reopenedFiltered, "Box").vector == nil)
            let filteredPixel = TestImages.pixel(CompositionRenderer.render(reopenedFiltered), x: 2, y: 2)
            #expect(filteredPixel.red > 200 && filteredPixel.blue > 200 && filteredPixel.green < 80)

            styled.layers[styledIndex].filters = []
            var outline = LayerEffect(kind: .stroke)
            outline.color = RGBAColor(red: 0, green: 0, blue: 1)
            outline.position = .inside
            styled.layers[styledIndex].effects = [outline]
            let outlinedSaved = try PXDWriter.fileWrapper(for: styled, original: styledFirst)
            let reopenedOutlined = try PXDReader.composition(from: outlinedSaved)
            #expect(try layer(reopenedOutlined, "Box").vector == nil)
            #expect(TestImages.isBlue(CompositionRenderer.render(reopenedOutlined), x: 0, y: 0))

            styled.layers[styledIndex].effects = []
            let backToShape = try PXDWriter.fileWrapper(for: styled, original: outlinedSaved)
            #expect(try rows(backToShape).first { $0.identifier == box.id.uuidString }?.type == PXDFormat.shapeLayer)
            let reopenedShape = try PXDReader.composition(from: backToShape)
            #expect(try layer(reopenedShape, "Box").vector != nil)

            var adjusted = try PXDReader.composition(from: source)
            var adjustment = adjusted.adjustmentLayer(.saturation)
            adjustment.adjustment?.amount = -0.5
            adjusted.layers.append(adjustment)
            let adjFirst = try PXDWriter.fileWrapper(for: adjusted, original: source)
            let adjIndex = try #require(adjusted.layers.firstIndex { $0.id == adjustment.id })
            adjusted.layers[adjIndex].adjustment = LayerFilter(kind: .gradientMap)
            let adjPixelSaved = try PXDWriter.fileWrapper(for: adjusted, original: adjFirst)
            #expect(try rows(adjPixelSaved).first { $0.identifier == adjustment.id.uuidString }?.type == PXDFormat.pixelLayer)
            let reopenedAdjPixel = try PXDReader.composition(from: adjPixelSaved)
            #expect(try !layer(reopenedAdjPixel, adjustment.name).isAdjustment)
            let expectedPixel = TestImages.pixel(CompositionRenderer.render(adjusted), x: 2, y: 2)
            let actualPixel = TestImages.pixel(CompositionRenderer.render(reopenedAdjPixel), x: 2, y: 2)
            #expect(abs(expectedPixel.red - actualPixel.red) < 5 && abs(expectedPixel.green - actualPixel.green) < 5 && abs(expectedPixel.blue - actualPixel.blue) < 5)

            var bright = LayerFilter(kind: .brightness)
            bright.amount = 0.25
            adjusted.layers[adjIndex].adjustment = bright
            let adjBackSaved = try PXDWriter.fileWrapper(for: adjusted, original: adjPixelSaved)
            #expect(try rows(adjBackSaved).first { $0.identifier == adjustment.id.uuidString }?.type == PXDFormat.adjustmentsLayer)
            let reopenedAdj = try PXDReader.composition(from: adjBackSaved)
            #expect(reopenedAdj.layers.first { $0.isAdjustment }?.adjustment?.kind == .brightness)
            #expect(reopenedAdj.layers.first { $0.isAdjustment }?.adjustment?.amount == 0.25)
        }
    }

    @Test func deletingLayerWithoutStorableInfoTableStillReportsRealErrors() throws {
        func withSQL(_ sql: String) throws -> FileWrapper {
            let parts = try PXDWriter.Parts(try document())
            let database = try PXDFormat.Database(data: try #require(parts.data(PXDFormat.databaseName)), writable: true)
            try database.execute(sql)
            parts.replace(PXDFormat.databaseName, with: try database.finish())
            return parts.write()
        }

        let withoutTable = try withSQL("DROP TABLE storable_info")
        var deleted = try PXDReader.composition(from: withoutTable)
        deleted.layers.removeAll { $0.name == "Red" }
        let saved = try PXDWriter.fileWrapper(for: deleted, original: withoutTable)
        #expect(try rows(saved).map(\.identifier) == ["TEXT", "BLUE"])

        let failingDelete = try withSQL("CREATE TRIGGER fail_storable BEFORE DELETE ON storable_info BEGIN SELECT RAISE(ABORT, 'fail'); END")
        var blocked = try PXDReader.composition(from: failingDelete)
        blocked.layers.removeAll { $0.name == "Blue" }
        #expect(throws: PXDWriter.Failure.self) {
            _ = try PXDWriter.fileWrapper(for: blocked, original: failingDelete)
        }
    }
}
