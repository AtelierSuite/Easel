import CoreGraphics
import Foundation
import Paintbrush

enum PortablePDF {
    private static func type(_ text: TextContent) -> (font: String, bytes: [UInt8], origin: CGPoint)? {
        guard text.background == nil, text.outline == nil, text.boxWidth == nil,
              text.fontSize >= 1, text.fontSize <= 2048, !text.string.isEmpty, text.string.utf16.count <= 4096,
              (text.runs ?? []).count <= 512, (text.runs ?? []).allSatisfy({ run in
                  var style = run.style
                  style.kerning = nil
                  return style.isPlain && run.location >= 0 && run.location <= text.string.utf16.count &&
                      run.length > 0 && run.length <= text.string.utf16.count - run.location && abs(run.style.kerning ?? 0) <= 10
              }),
              let bytes = PDFImport.winAnsi(text.string), let origin = TextRenderer.setRuns(for: text).runs.first?.origin else { return nil }
        let family: String
        switch text.fontName {
        case "Helvetica", "Arial": family = "Helvetica"
        case "Times", "Times New Roman": family = "Times"
        case "Courier", "Courier New": family = "Courier"
        case nil: family = text.design == .monospaced ? "Courier" : text.design == .serif ? "Times" : "Helvetica"
        default: return nil
        }
        var face = text.isBold ? "Bold" : ""
        if text.isItalic { face += family == "Times" ? "Italic" : "Oblique" }
        if face.isEmpty, family == "Times" { face = "Roman" }
        return (face.isEmpty ? family : family + "-" + face, bytes, origin)
    }

    private static func gradient(_ path: VectorPath) -> [PaintGradient.Stop]? {
        guard path.isClosed, path.fill != nil, let gradient = path.fillGradient,
              [.linear, .radial, .reflected].contains(gradient.kind) else { return nil }
        var stops = gradient.sortedStops
        guard stops.count <= (gradient.kind == .reflected ? 62 : 128), stops.allSatisfy({ (0...1).contains($0.location) && $0.color.alpha == stops[0].color.alpha }),
              zip(stops, stops.dropFirst()).allSatisfy({ $1.location - $0.location > 0.00001 }) else { return nil }
        if stops[0].location > 0 { stops.insert(.init(location: 0, color: stops[0].color), at: 0) }
        if let last = stops.last, last.location < 1 { stops.append(.init(location: 1, color: last.color)) }
        guard stops.count <= 128 else { return nil }
        if gradient.kind == .reflected {
            let left = stops.reversed().dropLast().map { PaintGradient.Stop(location: (1 - $0.location) / 2, color: $0.color) }
            stops = left + stops.map { PaintGradient.Stop(location: (1 + $0.location) / 2, color: $0.color) }
        }
        return stops
    }

    static func data(for composition: Composition) -> Data {
        var objects: [Data] = []
        func add(_ data: Data) -> String {
            objects.append(data)
            return "\(objects.count) 0 R"
        }
        func stream(_ bytes: Data, attributes: String = "") -> String {
            add(Data("<< \(attributes) /Length \(bytes.count) >>\nstream\n".utf8) + bytes + Data("\nendstream".utf8))
        }
        let w = Int(composition.size.width), h = Int(composition.size.height)
        _ = add(Data("<< /Type /Catalog /Pages 2 0 R >>".utf8))
        _ = add(Data("<< /Type /Pages /Count 1 /Kids [3 0 R] >>".utf8))
        _ = add(Data())
        var commands = "q 1 0 0 -1 0 \(h) cm\n"
        var resources = ""
        var layers = CompositionRenderer.drawnLayers(composition)
        var editable: [Layer] = []
        var words: [UUID: (font: String, bytes: [UInt8], origin: CGPoint)] = [:]
        while let layer = layers.last {
            if !layer.isVisible { layers.removeLast(); continue }
            guard layer.blendMode == .normal, !layer.isClipped, layer.opacity == 1, layer.fillOpacity == 1,
                  !layer.hasActiveFilters, !layer.isStyled, layer.activeMask == nil else { break }
            if let text = layer.text, let line = type(text) {
                words[layer.id] = line
                editable.append(layers.removeLast())
                continue
            }
            guard let vector = layer.vector,
                  vector.paths.flatMap(\.appearances).allSatisfy({ path in
                      let style = path.strokeStyleOrDefault
                      return path.text == nil && (path.fillGradient == nil || gradient(path) != nil) && path.fillPattern == nil &&
                          style.profile == .uniform && style.startArrow == .none && style.endArrow == .none &&
                          (!path.isClosed || style.alignment == .center)
                  }) else { break }
            editable.append(layers.removeLast())
        }
        if !layers.isEmpty {
            let image = CompositionRenderer.render(layers: layers, size: composition.size)
            let pixels = Pixels.straight(image)
            var rgb = Data(), alpha = Data()
            rgb.reserveCapacity(w * h * 3)
            alpha.reserveCapacity(w * h)
            for i in stride(from: 0, to: pixels.count, by: 4) {
                rgb.append(pixels[i])
                rgb.append(pixels[i + 1])
                rgb.append(pixels[i + 2])
                alpha.append(pixels[i + 3])
            }
            let attrs = "/Type /XObject /Subtype /Image /Width \(w) /Height \(h) /BitsPerComponent 8"
            let mask = stream(alpha, attributes: "\(attrs) /ColorSpace /DeviceGray")
            let bitmap = stream(rgb, attributes: "\(attrs) /ColorSpace /DeviceRGB /SMask \(mask)")
            resources = "/XObject << /Im \(bitmap) >>"
            commands += "q \(w) 0 0 -\(h) 0 \(h) cm /Im Do Q\n"
        }
        func n(_ value: Double) -> String {
            String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), value)
        }
        func color(_ c: RGBAColor) -> String { "\(n(c.red)) \(n(c.green)) \(n(c.blue))" }
        func point(_ p: CGPoint) -> String { "\(n(p.x)) \(n(p.y))" }
        let fonts = Set(words.values.map(\.font)).sorted()
        if !fonts.isEmpty {
            resources += " /Font << "
            for font in fonts {
                let ref = add(Data("<< /Type /Font /Subtype /Type1 /BaseFont /\(font) /Encoding /WinAnsiEncoding >>".utf8))
                resources += "/\(font) \(ref) "
            }
            resources += ">>"
        }
        var shadings: [String] = []
        func shade(_ path: VectorPath, stops: [PaintGradient.Stop]) -> String {
            let line = path.gradientLine
            let radial = path.fillGradient?.kind == .radial
            let coords: String
            if radial {
                let radius = hypot(line.end.x - line.start.x, line.end.y - line.start.y)
                coords = "\(point(line.start)) 0 \(point(line.start)) \(n(radius))"
            } else {
                let mirror = CGPoint(x: 2 * line.start.x - line.end.x, y: 2 * line.start.y - line.end.y)
                coords = point(path.fillGradient?.kind == .reflected ? mirror : line.start) + " " + point(line.end)
            }
            let segments = zip(stops, stops.dropFirst()).map { a, b in
                "<< /FunctionType 2 /Domain [0 1] /C0 [\(color(a.color))] /C1 [\(color(b.color))] /N 1 >>"
            }
            let bounds = stops.dropFirst().dropLast().map { n($0.location) }.joined(separator: " ")
            let encode = String(repeating: "0 1 ", count: segments.count)
            let function = segments.count == 1 ? segments[0] :
                "<< /FunctionType 3 /Domain [0 1] /Functions [\(segments.joined(separator: " "))] /Bounds [\(bounds)] /Encode [\(encode)] >>"
            let ref = add(Data("<< /ShadingType \(radial ? 3 : 2) /ColorSpace /DeviceRGB /Coords [\(coords)] /Extend [true true] /Function \(function) >>".utf8))
            let name = "/Sh\(shadings.count)"
            shadings.append(name + " " + ref)
            return name
        }
        var states: [String: String] = [:]
        func alpha(_ fill: Double, _ stroke: Double) -> String {
            if fill == 1, stroke == 1 { return "" }
            let entry = "/ca \(n(fill)) /CA \(n(stroke))"
            if let name = states[entry] { return name + " gs " }
            let name = "/GS\(states.count)"
            states[entry] = name
            return name + " gs "
        }
        for layer in editable.reversed() {
            let t = layer.affineTransform
            commands += "q " + [t.a, t.b, t.c, t.d, t.tx, t.ty].map(n).joined(separator: " ") + " cm 1 J 1 j\n"
            if let line = words[layer.id], let text = layer.text {
                commands += alpha(text.color.alpha, 1) + "\(color(text.color)) rg BT /\(line.font) \(n(text.fontSize)) Tf \(n((text.tracking ?? 0) * text.fontSize)) Tc "
                commands += "1 0 0 -1 \(point(line.origin)) Tm ["
                var spacing = [Double](repeating: 0, count: line.bytes.count)
                for run in text.runs ?? [] where run.location >= 0 && run.location < spacing.count {
                    for i in run.location..<min(spacing.count, run.location + run.length) { spacing[i] = run.style.kerning ?? 0 }
                }
                let hex = Array("0123456789ABCDEF")
                commands += "<"
                for (i, byte) in line.bytes.enumerated() {
                    commands.append(hex[Int(byte >> 4)])
                    commands.append(hex[Int(byte & 15)])
                    if spacing[i] != 0 { commands += "> \(n(-1000 * spacing[i])) <" }
                }
                commands += ">] TJ ET Q\n"
                continue
            }
            for path in layer.vector!.paths.flatMap(\.appearances) {
                let fill = path.isClosed ? path.fill : nil
                let stroke = path.strokeWidth > 0 ? path.stroke : nil
                guard fill != nil || stroke != nil else { continue }
                let stops = gradient(path)
                commands += "q " + alpha(stops?.first?.color.alpha ?? fill?.alpha ?? 1, stroke?.alpha ?? 1)
                if let fill { commands += "\(color(fill)) rg\n" }
                if let stroke {
                    let style = path.strokeStyleOrDefault
                    let cap = style.dash == .dotted ? VectorStrokeStyle.Cap.round : style.cap
                    let lengths = style.dashLengths(width: path.strokeWidth)
                    commands += "\(color(stroke)) RG \(n(path.strokeWidth)) w "
                    commands += "\(cap == .butt ? 0 : cap == .round ? 1 : 2) J "
                    commands += "\(style.join == .miter ? 0 : style.join == .round ? 1 : 2) j\n"
                    if !lengths.isEmpty {
                        commands += "[\(lengths.map { n($0) }.joined(separator: " "))] \(n(style.dashPhase)) d\n"
                    }
                }
                var outline = ""
                path.cgPath.applyWithBlock { item in
                    let p = item.pointee.points
                    switch item.pointee.type {
                    case .moveToPoint: outline += "\(point(p[0])) m\n"
                    case .addLineToPoint: outline += "\(point(p[0])) l\n"
                    case .addCurveToPoint: outline += "\(point(p[0])) \(point(p[1])) \(point(p[2])) c\n"
                    case .closeSubpath: outline += "h\n"
                    default: break
                    }
                }
                if let stops {
                    commands += "q\n" + outline + "W* n \(shade(path, stops: stops)) sh Q\n"
                    if stroke != nil { commands += outline + "S\n" }
                } else {
                    commands += outline + (fill == nil ? "S\n" : stroke == nil ? "f*\n" : "B*\n")
                }
                commands += "Q\n"
            }
            commands += "Q\n"
        }
        if !shadings.isEmpty { resources += " /Shading << \(shadings.joined(separator: " ")) >>" }
        if !states.isEmpty {
            resources += " /ExtGState << "
            for (entry, name) in states.sorted(by: { $0.value < $1.value }) {
                resources += "\(name) << /Type /ExtGState \(entry) >> "
            }
            resources += ">>"
        }
        let content = stream(Data((commands + "Q\n").utf8))
        objects[2] = Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(w) \(h)] /Resources << \(resources) >> /Contents \(content) >>".utf8)
        var file = Data("%PDF-1.4\n%âãÏÓ\n".utf8)
        var table = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for (index, obj) in objects.enumerated() {
            table += String(format: "%010d 00000 n \n", file.count)
            file += Data("\(index + 1) 0 obj\n".utf8) + obj + Data("\nendobj\n".utf8)
        }
        file += Data("\(table)trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(file.count)\n%%EOF\n".utf8)
        return file
    }
}
