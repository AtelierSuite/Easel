import CoreGraphics
import Foundation
import Paintbrush

enum PortablePDF {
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
        var vectors: [Layer] = []
        while let layer = layers.last {
            if !layer.isVisible { layers.removeLast(); continue }
            guard layer.blendMode == .normal, !layer.isClipped, layer.opacity == 1, layer.fillOpacity == 1,
                  !layer.hasActiveFilters, !layer.isStyled, layer.activeMask == nil, let vector = layer.vector,
                  vector.paths.flatMap(\.appearances).allSatisfy({ path in
                      path.text == nil && path.fillGradient == nil && path.fillPattern == nil &&
                      path.strokeStyleOrDefault == VectorStrokeStyle() &&
                      (path.fill?.alpha ?? 1) == 1 && (path.stroke?.alpha ?? 1) == 1
                  }) else { break }
            vectors.append(layers.removeLast())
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
        for layer in vectors.reversed() {
            let t = layer.affineTransform
            commands += "q " + [t.a, t.b, t.c, t.d, t.tx, t.ty].map(n).joined(separator: " ") + " cm 1 J 1 j\n"
            for path in layer.vector!.paths.flatMap(\.appearances) {
                let fill = path.isClosed ? path.fill : nil
                let stroke = path.strokeWidth > 0 ? path.stroke : nil
                guard fill != nil || stroke != nil else { continue }
                if let fill { commands += "\(color(fill)) rg\n" }
                if let stroke { commands += "\(color(stroke)) RG \(n(path.strokeWidth)) w\n" }
                path.cgPath.applyWithBlock { item in
                    let p = item.pointee.points
                    switch item.pointee.type {
                    case .moveToPoint: commands += "\(point(p[0])) m\n"
                    case .addLineToPoint: commands += "\(point(p[0])) l\n"
                    case .addCurveToPoint: commands += "\(point(p[0])) \(point(p[1])) \(point(p[2])) c\n"
                    case .closeSubpath: commands += "h\n"
                    default: break
                    }
                }
                commands += fill == nil ? "S\n" : stroke == nil ? "f*\n" : "B*\n"
            }
            commands += "Q\n"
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
