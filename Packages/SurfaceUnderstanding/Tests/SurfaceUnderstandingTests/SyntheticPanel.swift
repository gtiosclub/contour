//
//  SyntheticPanel.swift
//  SurfaceUnderstandingTests
//
//  A fake microwave panel drawn with CoreGraphics, so every lane has a photo to
//  run against before the real test set exists — and so CI never depends on a
//  JPEG someone forgot to commit.
//
//  Layout (matches `MockSurfaceMaps.microwave` so the two can be compared):
//  dark panel, six light buttons in a 3×2 grid, each with its label printed on
//  it. Bounds are in normalized panel space, y down, exactly like the mock.
//

import ContourCore
import ContourMocks
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum SyntheticPanel {

    /// Pixel size of the generated photo.
    static let size = PixelSize(width: 900, height: 600)

    /// The answer key: what a perfect detector should return for `photo()`.
    static var expected: SurfaceMap { MockSurfaceMaps.microwave }

    /// A JPEG-encoded `PanelPhoto` of the panel, filling the whole frame.
    ///
    /// Because the panel *is* the frame, the correct quad is
    /// `PanelQuad.fullFrame` and button bounds equal the mock's bounds.
    static func photo(orientation: PhotoOrientation = .up) throws -> PanelPhoto {
        let image = try render()
        let data = try encodeJPEG(image)
        return PanelPhoto(
            data: data,
            pixelSize: size,
            orientation: orientation,
            timestamp: Date(timeIntervalSince1970: 0)
        )
    }

    /// The same panel, but smaller and sitting inside a larger dark photo, as if
    /// shot from further back. The panel no longer fills the frame, so the
    /// correct quad is `quad`, not `.fullFrame`. Button bounds are unchanged:
    /// they are in panel space.
    static func insetPhoto() throws -> (photo: PanelPhoto, quad: PanelQuad) {
        let canvas = PixelSize(width: 1500, height: 1100)
        let panelRect = CGRect(x: 330, y: 240, width: size.width, height: size.height)

        let ctx = try context(canvas, background: CGColor(red: 0.03, green: 0.03, blue: 0.04, alpha: 1))
        ctx.draw(try render(), in: panelRect)
        let image = try makeImage(ctx)

        // `panelRect` is in y-up canvas pixels; corners are y-down fractions.
        func corner(_ x: CGFloat, _ yUp: CGFloat) -> ImagePoint {
            ImagePoint(x: Double(x) / Double(canvas.width), y: 1 - Double(yUp) / Double(canvas.height))
        }
        let quad = PanelQuad(
            topLeft: corner(panelRect.minX, panelRect.maxY),
            topRight: corner(panelRect.maxX, panelRect.maxY),
            bottomRight: corner(panelRect.maxX, panelRect.minY),
            bottomLeft: corner(panelRect.minX, panelRect.minY)
        )
        return (try photo(image, size: canvas), quad)
    }
    
    /// The inset panel with bright rectangles outside the panel.
    /// The detector should ignore those rectangles and only find buttons
    /// inside the supplied panel quad.
    static func insetPhotoWithClutter() throws -> (photo: PanelPhoto, quad: PanelQuad) {
        let canvas = PixelSize(width: 1500, height: 1100)
        let panelRect = CGRect(x: 330, y: 240, width: size.width, height: size.height)

        let ctx = try context(
            canvas,
            background: CGColor(red: 0.03, green: 0.03, blue: 0.04, alpha: 1)
        )

        ctx.draw(try render(), in: panelRect)

        ctx.setFillColor(CGColor(red: 0.88, green: 0.88, blue: 0.86, alpha: 1))

        ctx.fill(CGRect(x: 60, y: 80, width: 180, height: 100))
        ctx.fill(CGRect(x: 1180, y: 100, width: 220, height: 120))
        ctx.fill(CGRect(x: 80, y: 850, width: 200, height: 110))
        ctx.fill(CGRect(x: 1200, y: 820, width: 180, height: 140))

        let image = try makeImage(ctx)

        func corner(_ x: CGFloat, _ yUp: CGFloat) -> ImagePoint {
            ImagePoint(
                x: Double(x) / Double(canvas.width),
                y: 1 - Double(yUp) / Double(canvas.height)
            )
        }

        let quad = PanelQuad(
            topLeft: corner(panelRect.minX, panelRect.maxY),
            topRight: corner(panelRect.maxX, panelRect.maxY),
            bottomRight: corner(panelRect.maxX, panelRect.minY),
            bottomLeft: corner(panelRect.minX, panelRect.minY)
        )

        return (try photo(image, size: canvas), quad)
    }
    
    static func displayQuadPhoto(digitHeight: CGFloat = 50) throws -> (photo: PanelPhoto, displayQuad: PanelQuad) {
        let canvas = PixelSize(width: 1500, height: 1100)
        let ctx = try context(canvas, background: CGColor(gray: 0.9, alpha: 1))

        let display = CGRect(x: 550, y: 830, width: 400, height: 120)
        ctx.setFillColor(CGColor(gray: 0.15, alpha: 1))
        ctx.fill(display)

        ctx.setFillColor(CGColor(gray: 0.95, alpha: 1))
        for i in 0..<4 {
            ctx.fill(CGRect(
                x: 590 + CGFloat(i) * 85,
                y: 865,
                width: 24,
                height: digitHeight
            ))
        }

        ctx.setFillColor(CGColor(gray: 0.2, alpha: 1))
        for i in 0..<6 {
            ctx.fill(CGRect(
                x: 250 + CGFloat(i) * 170,
                y: 690,
                width: 120,
                height: 80
            ))
        }

        let image = try makeImage(ctx)

        func corner(_ x: CGFloat, _ yUp: CGFloat) -> ImagePoint {
            ImagePoint(
                x: Double(x) / Double(canvas.width),
                y: 1 - Double(yUp) / Double(canvas.height)
            )
        }

        let quad = PanelQuad(
            topLeft: corner(display.minX, display.maxY),
            topRight: corner(display.maxX, display.maxY),
            bottomRight: corner(display.maxX, display.minY),
            bottomLeft: corner(display.minX, display.minY)
        )

        return (try photo(image, size: canvas), quad)
    }


    /// Four square keys on a wide, short panel, like an oven's. In 0-1 panel
    /// space each key is about four times taller than it is wide.
    static func widePanelPhoto() throws -> (photo: PanelPhoto, quad: PanelQuad) {
        let canvas = PixelSize(width: 1500, height: 600)
        let panel = CGRect(x: 100, y: 150, width: 1300, height: 300)
        let ctx = try context(canvas, background: CGColor(gray: 0.9, alpha: 1))
        ctx.setFillColor(CGColor(gray: 0.2, alpha: 1))
        for i in 0..<4 {
            ctx.fill(CGRect(x: panel.minX + 150 + CGFloat(i) * 280, y: panel.minY + 90, width: 120, height: 120))
        }
        func corner(_ x: CGFloat, _ y: CGFloat) -> ImagePoint {
            ImagePoint(x: Double(x) / Double(canvas.width), y: 1 - Double(y) / Double(canvas.height))
        }
        let quad = PanelQuad(topLeft: corner(panel.minX, panel.maxY),
                             topRight: corner(panel.maxX, panel.maxY),
                             bottomRight: corner(panel.maxX, panel.minY),
                             bottomLeft: corner(panel.minX, panel.minY))
        return (try photo(try makeImage(ctx), size: canvas), quad)
    }

    /// Three labels on one continuous light strip, 20 px apart. Vision reads
    /// them as a single line ("Popcorn Beverage Defrost"), which is what a
    /// membrane keypad does too. The regions split the strip halfway between
    /// neighbouring labels; the panel fills the frame.
    static func tightRowPhoto() throws -> (photo: PanelPhoto, regions: [PanelRect], labels: [String]) {
        let labels = ["Popcorn", "Beverage", "Defrost"]
        let gap: CGFloat = 20
        let widths = labels.map { CTLineGetBoundsWithOptions(line($0), []).width }
        let total = widths.reduce(0, +) + gap * CGFloat(labels.count - 1)
        let y: CGFloat = 270, h: CGFloat = 60

        // Each label's own column, then widen to meet the neighbours halfway.
        var x = (CGFloat(size.width) - total) / 2
        var columns: [CGRect] = []
        for width in widths {
            columns.append(CGRect(x: x, y: y, width: width, height: h))
            x += width + gap
        }
        let cells = columns.indices.map { i -> CGRect in
            let left = i == 0 ? columns[i].minX - 40 : (columns[i - 1].maxX + columns[i].minX) / 2
            let right = i == columns.count - 1 ? columns[i].maxX + 40 : (columns[i].maxX + columns[i + 1].minX) / 2
            return CGRect(x: left, y: y, width: right - left, height: h)
        }

        let strip = cells.first!.union(cells.last!)
        let image = try render(buttons: zip(cells, labels).map { ($0, $1) }, strip: strip)
        let regions = cells.map {
            PanelRect(
                x: Double($0.minX) / Double(size.width), y: Double($0.minY) / Double(size.height),
                width: Double($0.width) / Double(size.width), height: Double($0.height) / Double(size.height)
            )
        }
        return (try photo(image, size: size), regions, labels)
    }

    /// A small labelled panel beside an optional, larger appliance door.
    static func smallPanelPhoto(scale: Double, door: Bool = false) throws -> (photo: PanelPhoto, quad: PanelQuad) {
        let canvas = PixelSize(width: 1600, height: 1200)
        let width = CGFloat(canvas.width) * scale
        let panel = CGRect(x: 760, y: 360, width: width, height: width * 2 / 3)
        let ctx = try context(canvas, background: CGColor(gray: 0.03, alpha: 1))
        if door {
            ctx.setFillColor(CGColor(gray: 0.8, alpha: 1))
            ctx.fill(CGRect(x: 40, y: 100, width: 650, height: 1000))
        }
        ctx.draw(try render(), in: panel)
        func corner(_ x: CGFloat, _ y: CGFloat) -> ImagePoint {
            ImagePoint(x: Double(x) / 1600, y: 1 - Double(y) / 1200)
        }
        let quad = PanelQuad(topLeft: corner(panel.minX, panel.maxY),
                             topRight: corner(panel.maxX, panel.maxY),
                             bottomRight: corner(panel.maxX, panel.minY),
                             bottomLeft: corner(panel.minX, panel.minY))
        return (try photo(try makeImage(ctx), size: canvas), quad)
    }

    /// The labelled panel in a portrait camera frame; width is a frame fraction.
    static func framedPhoto(width: Double, centerX: Double = 0.5) throws -> (photo: PanelPhoto, quad: PanelQuad) {
        let canvas = PixelSize(width: 720, height: 1280)
        let panelWidth = 720 * width
        let panelHeight = panelWidth * Double(size.height) / Double(size.width)
        let panel = CGRect(x: 720 * centerX - panelWidth / 2,
                           y: (1280 - panelHeight) / 2, width: panelWidth, height: panelHeight)
        let ctx = try context(canvas, background: CGColor(gray: 0.03, alpha: 1))
        ctx.draw(try render(), in: panel)
        func corner(_ x: CGFloat, _ y: CGFloat) -> ImagePoint {
            ImagePoint(x: Double(x) / 720, y: 1 - Double(y) / 1280)
        }
        let quad = PanelQuad(topLeft: corner(panel.minX, panel.maxY),
                             topRight: corner(panel.maxX, panel.maxY),
                             bottomRight: corner(panel.maxX, panel.minY),
                             bottomLeft: corner(panel.minX, panel.minY))
        return (try photo(try makeImage(ctx), size: canvas), quad)
    }

    /// Four keys sitting on a raised plate, plus two loose keys beside it.
    /// Vision finds the plate as a rectangle too, with the same confidence as
    /// the keys, so a "keep the bigger box" rule would return the plate and
    /// lose the four keys on it. Returns the six keys in panel space; the panel
    /// fills the frame.
    static func groupedKeysPhoto() throws -> (photo: PanelPhoto, keys: [PanelRect]) {
        let ctx = try context(size, background: CGColor(red: 0.12, green: 0.12, blue: 0.13, alpha: 1))
        ctx.translateBy(x: 0, y: CGFloat(size.height))
        ctx.scaleBy(x: 1, y: -1)

        let w = CGFloat(size.width), h = CGFloat(size.height)
        let plate = CGRect(x: 0.08 * w, y: 0.15 * h, width: 0.40 * w, height: 0.44 * h)
        ctx.setFillColor(CGColor(gray: 0.45, alpha: 1))
        ctx.fill(plate)

        let gap: CGFloat = 18
        let keyWidth = (plate.width - 3 * gap) / 2
        let keyHeight = (plate.height - 3 * gap) / 2
        var keys: [CGRect] = []
        for row in 0..<2 {
            for column in 0..<2 {
                keys.append(CGRect(
                    x: plate.minX + gap + CGFloat(column) * (keyWidth + gap),
                    y: plate.minY + gap + CGFloat(row) * (keyHeight + gap),
                    width: keyWidth, height: keyHeight
                ))
            }
        }
        for x in [0.60, 0.78] {
            keys.append(CGRect(x: x * w, y: 0.30 * h, width: 0.14 * w, height: 0.16 * h))
        }

        ctx.setFillColor(CGColor(red: 0.88, green: 0.88, blue: 0.86, alpha: 1))
        keys.forEach { ctx.fill($0) }

        let rects = keys.map {
            PanelRect(
                x: Double($0.minX / w), y: Double($0.minY / h),
                width: Double($0.width / w), height: Double($0.height / h)
            )
        }
        return (try photo(try makeImage(ctx), size: size), rects)
    }
    
    static func duplicateLabelPhoto() throws -> (photo: PanelPhoto, key: PanelRect) {
        let ctx = try context(
            size,
            background: CGColor(red: 0.12, green: 0.12, blue: 0.13, alpha: 1)
        )

        ctx.translateBy(x: 0, y: CGFloat(size.height))
        ctx.scaleBy(x: 1, y: -1)

        let key = CGRect(
            x: 0.30 * CGFloat(size.width),
            y: 0.30 * CGFloat(size.height),
            width: 0.40 * CGFloat(size.width),
            height: 0.30 * CGFloat(size.height)
        )

        ctx.setFillColor(CGColor(red: 0.88, green: 0.88, blue: 0.86, alpha: 1))
        ctx.fill(key)

        ctx.setFillColor(CGColor(red: 0.20, green: 0.20, blue: 0.20, alpha: 1))
        ctx.fill(CGRect(
            x: key.minX + 70,
            y: key.minY + 35,
            width: key.width - 140,
            height: 50
        ))

        ctx.fill(CGRect(
            x: key.minX + 80,
            y: key.minY + 40,
            width: key.width - 160,
            height: 40
        ))

        let keyRect = PanelRect(
            x: Double(key.minX / CGFloat(size.width)),
            y: Double(key.minY / CGFloat(size.height)),
            width: Double(key.width / CGFloat(size.width)),
            height: Double(key.height / CGFloat(size.height))
        )

        let image = try makeImage(ctx)

        return (try photo(image, size: size), keyRect)
    }

    /// Three dark keys on a light panel with their labels printed UNDER them,
    /// not on them, like a ▷ key with "START" below it. Returns the keys and
    /// their labels in panel space; the panel fills the frame.
    static func labelsUnderKeysPhoto() throws -> (photo: PanelPhoto, keys: [PanelRect], labels: [String]) {
        let labels = ["START", "STOP", "CLEAR"]
        let ctx = try context(size, background: CGColor(gray: 0.9, alpha: 1))
        ctx.translateBy(x: 0, y: CGFloat(size.height))
        ctx.scaleBy(x: 1, y: -1)

        let w = CGFloat(size.width), h = CGFloat(size.height)
        var keys: [CGRect] = []
        for (i, label) in labels.enumerated() {
            let key = CGRect(x: (0.12 + 0.28 * CGFloat(i)) * w, y: 0.30 * h, width: 0.16 * w, height: 0.18 * h)
            ctx.setFillColor(CGColor(gray: 0.35, alpha: 1))
            ctx.fill(key)
            draw(label, centeredIn: CGRect(x: key.minX, y: key.maxY + 8, width: key.width, height: 40), in: ctx)
            keys.append(key)
        }

        let rects = keys.map {
            PanelRect(x: Double($0.minX / w), y: Double($0.minY / h),
                      width: Double($0.width / w), height: Double($0.height / h))
        }
        return (try photo(try makeImage(ctx), size: size), rects, labels)
    }

    /// A flat membrane keypad: labels printed in a 3 × 2 grid on a light panel,
    /// with no key outlines at all. The panel sits on a darker appliance front,
    /// so it has an edge to find, like the real ones.
    static func printedKeypadPhoto() throws -> (photo: PanelPhoto, labels: [String]) {
        let labels = ["Popcorn", "Pizza", "Defrost", "Start", "Stop", "Clear"]
        let ctx = try context(size, background: CGColor(gray: 0.3, alpha: 1))
        ctx.translateBy(x: 0, y: CGFloat(size.height))
        ctx.scaleBy(x: 1, y: -1)

        let w = CGFloat(size.width), h = CGFloat(size.height)
        ctx.setFillColor(CGColor(gray: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0.06 * w, y: 0.08 * h, width: 0.88 * w, height: 0.84 * h))
        for (i, label) in labels.enumerated() {
            let cell = CGRect(x: (0.06 + 0.29 * CGFloat(i % 3)) * w, y: (0.2 + 0.35 * CGFloat(i / 3)) * h,
                              width: 0.29 * w, height: 0.25 * h)
            draw(label, centeredIn: cell, in: ctx)
        }
        return (try photo(try makeImage(ctx), size: size), labels)
    }

    /// A dark control panel with an optional green clock display and six keys.
    static func displayPhoto(time: String?) throws -> PanelPhoto {
        let displaySize = PixelSize(width: 900, height: 1200)
        let ctx = try context(displaySize, background: CGColor(red: 0.12, green: 0.12, blue: 0.13, alpha: 1))
        ctx.translateBy(x: 0, y: CGFloat(displaySize.height))
        ctx.scaleBy(x: 1, y: -1)

        let w = CGFloat(displaySize.width), h = CGFloat(displaySize.height)
        let display = CGRect(x: 0.16 * w, y: 0.08 * h, width: 0.68 * w, height: 0.22 * h)
        ctx.setFillColor(CGColor(red: 0.025, green: 0.035, blue: 0.03, alpha: 1))
        ctx.fill(display)
        if let time {
            draw(
                time,
                centeredIn: display,
                in: ctx,
                size: 96,
                color: CGColor(red: 0.25, green: 0.95, blue: 0.35, alpha: 1)
            )
        }

        let labels = ["Popcorn", "Pizza", "Defrost", "Start", "Stop", "Clear"]
        for (index, label) in labels.enumerated() {
            let cell = CGRect(
                x: (0.10 + 0.30 * CGFloat(index % 3)) * w,
                y: (0.42 + 0.28 * CGFloat(index / 3)) * h,
                width: 0.20 * w,
                height: 0.13 * h
            )
            ctx.setFillColor(CGColor(gray: 0.88, alpha: 1))
            ctx.fill(cell)
            draw(label, centeredIn: cell, in: ctx)
        }
        return try photo(try makeImage(ctx), size: displaySize)
    }

    /// A phone-style keypad printed on a light panel, in a portrait camera frame,
    /// with Start printed below it. Returns where each digit is in the image.
    ///
    /// `below` replaces the word Start, `outlined` draws a key box around each label,
    /// and `height` cuts the frame off short.
    static func keypadPhoto(below: String? = "Start", outlined: Bool = false, height: Int = 1280,
                            besideZero: (left: String, right: String) = ("Clock", "Timer")) throws -> (photo: PanelPhoto, keys: [Character: ImagePoint]) {
        let canvas = PixelSize(width: 720, height: height)
        let ctx = try context(canvas, background: CGColor(gray: 0.3, alpha: 1))
        ctx.translateBy(x: 0, y: CGFloat(canvas.height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setFillColor(CGColor(gray: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 160, y: 300, width: 400, height: 640))

        var keys: [Character: ImagePoint] = [:]
        let rows: [(y: CGFloat, labels: [(column: CGFloat, text: String)])] = [
            (420, [(0, "1"), (1, "2"), (2, "3")]), (490, [(0, "4"), (1, "5"), (2, "6")]),
            (560, [(0, "7"), (1, "8"), (2, "9")]), (630, [(0, besideZero.left), (1, "0"), (2, besideZero.right)]),
            (760, below.map { [(2, $0)] } ?? []),
        ]
        for row in rows {
            for label in row.labels {
                let x = 270 + label.column * 90
                let cell = CGRect(x: x - 40, y: row.y - 30, width: 80, height: 60)
                // A "\n" prints the label on two lines, as real panels do.
                let lines = label.text.components(separatedBy: "\n")
                for (index, text) in lines.enumerated() {
                    draw(text, centeredIn: cell.offsetBy(dx: 0, dy: (CGFloat(index) - CGFloat(lines.count - 1) / 2) * 30), in: ctx)
                }
                if outlined {
                    let width = CTLineGetBoundsWithOptions(line(label.text), []).width + 24
                    ctx.setStrokeColor(CGColor(gray: 0.1, alpha: 1))
                    ctx.setLineWidth(3)
                    ctx.stroke(cell.insetBy(dx: (80 - max(80, width)) / 2, dy: 0))
                }
                if label.text.count == 1 {
                    keys[Character(label.text)] = ImagePoint(x: Double(x) / 720, y: Double(row.y) / Double(height))
                }
            }
        }
        return (try photo(try makeImage(ctx), size: canvas), keys)
    }

    // MARK: - Drawing

    private static func render() throws -> CGImage {
        let buttons = expected.buttons.map { button -> (CGRect, String?) in
            let r = button.bounds
            let rect = CGRect(
                x: r.minX * Double(size.width), y: r.minY * Double(size.height),
                width: r.width * Double(size.width), height: r.height * Double(size.height)
            )
            return (rect, button.label)
        }
        return try render(buttons: buttons, strip: nil)
    }

    /// Draws a panel at `size`. `buttons` and `strip` are in y-down panel
    /// pixels. With a `strip`, the buttons share one continuous light surface
    /// instead of each getting their own.
    private static func render(buttons: [(CGRect, String?)], strip: CGRect?) throws -> CGImage {
        let ctx = try context(size, background: CGColor(red: 0.12, green: 0.12, blue: 0.13, alpha: 1))

        // CoreGraphics is y-UP. Flip once so we can draw in y-DOWN panel space
        // and have it land where the mock says it lands.
        ctx.translateBy(x: 0, y: CGFloat(size.height))
        ctx.scaleBy(x: 1, y: -1)

        let light = CGColor(red: 0.88, green: 0.88, blue: 0.86, alpha: 1)
        if let strip {
            ctx.setFillColor(light)
            ctx.fill(strip)
        }
        for (rect, label) in buttons {
            if strip == nil {
                ctx.setFillColor(light)
                ctx.fill(rect)
            }
            if let label {
                draw(label, centeredIn: rect, in: ctx)
            }
        }
        return try makeImage(ctx)
    }

    private static func context(_ size: PixelSize, background: CGColor) throws -> CGContext {
        guard
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let ctx = CGContext(
                data: nil, width: size.width, height: size.height,
                bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { throw SurfaceUnderstandingError.underlying("no context") }
        ctx.setFillColor(background)
        ctx.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
        return ctx
    }

    private static func makeImage(_ ctx: CGContext) throws -> CGImage {
        guard let image = ctx.makeImage() else {
            throw SurfaceUnderstandingError.underlying("no image")
        }
        return image
    }

    private static func photo(_ image: CGImage, size: PixelSize) throws -> PanelPhoto {
        PanelPhoto(
            data: try encodeJPEG(image),
            pixelSize: size,
            timestamp: Date(timeIntervalSince1970: 0)
        )
    }

    private static func line(
        _ text: String,
        size: CGFloat = 26,
        color: CGColor = CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1),
        kern: CGFloat = 0
    ) -> CTLine {
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        var attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]
        if kern != 0 {
            attrs[NSAttributedString.Key(kCTKernAttributeName as String)] = kern
        }
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    }

    private static func draw(
        _ text: String,
        centeredIn rect: CGRect,
        in ctx: CGContext,
        size: CGFloat = 26,
        color: CGColor = CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1),
        kern: CGFloat = 0
    ) {
        let line = line(text, size: size, color: color, kern: kern)
        let bounds = CTLineGetBoundsWithOptions(line, [])

        // Text is drawn y-up; undo the flip locally so glyphs are not mirrored.
        ctx.saveGState()
        ctx.translateBy(x: rect.midX - bounds.width / 2, y: rect.midY + bounds.height / 2 - bounds.origin.y)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private static func encodeJPEG(_ image: CGImage) throws -> Data {
        let out = NSMutableData()
        guard
            let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw SurfaceUnderstandingError.underlying("no destination") }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw SurfaceUnderstandingError.underlying("encode failed")
        }
        return out as Data
    }
}
