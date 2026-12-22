import AppKit
import Testing
@testable import SnapWorkbench

@Suite("标注编辑器核心")
@MainActor
struct EditorTests {
    /// Samples raw CGImage scanlines: y = 0 is the top row, independent of AppKit view flipping.
    private static func rgba(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        let bytes = CFDataGetBytePtr(image.dataProvider!.data!)!
        let offset = y * image.bytesPerRow + x * 4
        return (0..<4).map { bytes[offset + $0] }
    }

    private static func image(width: Int = 80, height: Int = 60, logicalSize: CGSize = CGSize(width: 40, height: 30),
                              pixel: (Int, Int) -> [UInt8] = { _, _ in [255, 255, 255, 255] }) -> NSImage {
        var bytes = [UInt8]()
        for y in 0..<height {
            for x in 0..<width { bytes.append(contentsOf: pixel(x, y)) }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let bitmap = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                             bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                             bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                             provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return NSImage(cgImage: bitmap, size: logicalSize)
    }

    @Test
    func testRetinaRedactionPreservesPixelSizeAndTopLeftCoordinates() throws {
        let document = try AnnotationDocument(image: Self.image())
        var style = AnnotationStyle()
        style.color = .black
        document.add(Annotation(tool: .redact, start: CGPoint(x: 4, y: 3), end: CGPoint(x: 14, y: 10), style: style))
        let result = try #require(document.renderedImage().bitmapCGImage)
        #expect(result.width == 80)
        #expect(result.height == 60)
        #expect(Self.rgba(result, 9, 7) == [0, 0, 0, 255])
        #expect(Self.rgba(result, 27, 19) == [0, 0, 0, 255])
        #expect(Self.rgba(result, 9, 45) == [255, 255, 255, 255], Comment(rawValue: "Redaction must not be vertically mirrored"))
        #expect(Self.rgba(result, 7, 7) == [255, 255, 255, 255])
        #expect(Self.rgba(result, 28, 7) == [255, 255, 255, 255])
    }

    @Test
    func testUnannotatedExportPreservesSourceOrientation() throws {
        let image = Self.image(pixel: { _, y in y < 30 ? [255, 0, 0, 255] : [0, 0, 255, 255] })
        let document = try AnnotationDocument(image: image)
        let result = try #require(document.renderedImage().bitmapCGImage)
        #expect(Self.rgba(result, 10, 2) == [255, 0, 0, 255])
        #expect(Self.rgba(result, 10, 57) == [0, 0, 255, 255])
    }

    @Test
    func testRedactionIsOpaqueAndCoversFractionalPixelEdges() throws {
        let document = try AnnotationDocument(image: Self.image())
        var style = AnnotationStyle()
        style.color = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.05)
        document.add(Annotation(tool: .redact, start: CGPoint(x: 2.2, y: 2.2), end: CGPoint(x: 4.1, y: 4.1), style: style))
        let result = try #require(document.renderedImage().bitmapCGImage)
        for y in 4...8 {
            for x in 4...8 { #expect(Self.rgba(result, x, y) == [0, 0, 0, 255]) }
        }
        #expect(Self.rgba(result, 3, 4) == [255, 255, 255, 255])
    }

    @Test
    func testPixelRectUsesIndependentScalesAndClipsToImage() {
        let result = AnnotationRenderer.pixelRect(for: CGRect(x: -2.5, y: 3.1, width: 8.7, height: 50),
                                                  imageSize: CGSize(width: 40, height: 30), pixelWidth: 120, pixelHeight: 60)
        #expect(result == CGRect(x: 0, y: 6, width: 19, height: 54))
        #expect(AnnotationRenderer.pixelRect(for: CGRect(x: 45, y: 0, width: 10, height: 10),
                                                   imageSize: CGSize(width: 40, height: 30), pixelWidth: 80, pixelHeight: 60).isNull)
    }

    @Test
    func testMosaicChangesActualPixelsAndKeepsBlockOrientation() throws {
        let image = Self.image(pixel: { x, y in
            if y >= 30 { return [0, 0, 255, 255] }
            return x % 2 == 0 ? [255, 0, 0, 255] : [0, 255, 0, 255]
        })
        let document = try AnnotationDocument(image: image)
        var style = AnnotationStyle()
        style.mosaicBlockSize = 5
        document.add(Annotation(tool: .mosaic, start: CGPoint(x: 5, y: 5), end: CGPoint(x: 35, y: 25), style: style))
        let result = try #require(document.renderedImage().bitmapCGImage)
        let a = Self.rgba(result, 12, 12), b = Self.rgba(result, 13, 12)
        #expect(a == b, Comment(rawValue: "Adjacent source stripes must become one real pixelated block"))
        #expect(a[0] > 20)
        #expect(a[1] > 20)
        #expect(a[2] < 10, Comment(rawValue: "Top mosaic must still contain top source colors"))
        #expect(Self.rgba(result, 12, 45) == [0, 0, 255, 255])
        #expect(Self.rgba(result, 8, 12) == [255, 0, 0, 255], Comment(rawValue: "Outside mosaic is unchanged"))
    }

    @Test
    func testMosaicSamplesEarlierAnnotations() throws {
        let document = try AnnotationDocument(image: Self.image())
        var style = AnnotationStyle()
        style.color = .black
        document.add(Annotation(tool: .redact, start: CGPoint(x: 5, y: 5), end: CGPoint(x: 20, y: 20), style: style))
        document.add(Annotation(tool: .mosaic, start: CGPoint(x: 5, y: 5), end: CGPoint(x: 20, y: 20)))
        let result = try #require(document.renderedImage().bitmapCGImage)
        #expect(Self.rgba(result, 20, 20) == [0, 0, 0, 255], Comment(rawValue: "A later mosaic must not reveal the original source under redaction"))
    }

    @Test
    func testMoveDeleteUndoRedoAndBranchingHistory() throws {
        let document = try AnnotationDocument(image: Self.image())
        let original = Annotation(tool: .rectangle, start: CGPoint(x: 2, y: 3), end: CGPoint(x: 12, y: 13))
        document.add(original)
        let moved = original.translated(by: CGSize(width: 8, height: 4))
        document.replace(moved)
        #expect(document.annotations[0].start == CGPoint(x: 10, y: 7))
        document.undo()
        #expect(document.annotations[0].start == original.start)
        document.redo()
        #expect(document.annotations[0].start == moved.start)
        document.remove(id: original.id)
        #expect(document.annotations.isEmpty)
        document.undo()
        #expect(document.annotations[0].id == original.id)
        #expect(document.canRedo)
        document.add(Annotation(tool: .number, start: .zero, number: 3))
        #expect(!(document.canRedo), Comment(rawValue: "Editing after undo must discard the abandoned redo branch"))
        #expect(document.nextNumber == 4)
        document.undo()
        #expect(document.nextNumber == 1)
    }

    @Test
    func testTopmostHitTestingAndBrushSegmentDistance() throws {
        let document = try AnnotationDocument(image: Self.image())
        let bottom = Annotation(tool: .rectangle, start: .zero, end: CGPoint(x: 30, y: 25))
        let top = Annotation(tool: .ellipse, start: CGPoint(x: 5, y: 5), end: CGPoint(x: 20, y: 20))
        document.add(bottom)
        document.add(top)
        #expect(document.annotation(at: CGPoint(x: 12, y: 12))?.id == top.id)
        let brush = Annotation(tool: .pen, start: .zero, points: [.zero, CGPoint(x: 20, y: 20)])
        #expect(brush.hitTest(CGPoint(x: 10, y: 11), tolerance: 2))
        #expect(!(brush.hitTest(CGPoint(x: 0, y: 20), tolerance: 2)))
        let moved = brush.translated(by: CGSize(width: 4, height: 6))
        #expect(moved.points == [CGPoint(x: 4, y: 6), CGPoint(x: 24, y: 26)])
    }

    @Test
    func testRectangleArrowBrushTextAndNumberWritePixels() throws {
        for tool in [AnnotationTool.rectangle, .ellipse, .arrow, .pen, .text, .number] {
            let document = try AnnotationDocument(image: Self.image(width: 160, height: 120, logicalSize: CGSize(width: 80, height: 60)))
            var style = AnnotationStyle()
            style.color = .black
            style.fontSize = 18
            let annotation = Annotation(tool: tool, start: CGPoint(x: 10, y: 10), end: CGPoint(x: 55, y: 40),
                                        points: [CGPoint(x: 10, y: 10), CGPoint(x: 55, y: 40)], text: "标注 A", number: 2, style: style)
            document.add(annotation)
            let result = try #require(document.renderedImage().bitmapCGImage)
            let bitmap = NSBitmapImageRep(cgImage: result)
            var darkPixels = 0
            for y in 0..<result.height {
                for x in 0..<result.width {
                    if (bitmap.colorAt(x: x, y: y)?.redComponent ?? 1) < 0.4 { darkPixels += 1 }
                }
            }
            #expect(darkPixels > 30, Comment(rawValue: "\(tool) must be flattened into actual bitmap pixels"))
        }
    }

    @Test
    func testCanvasCoordinateConversionWithCenteredZoomedImage() throws {
        let document = try AnnotationDocument(image: Self.image())
        let canvas = AnnotationCanvasView(document: document)
        canvas.layoutCanvas(viewport: CGSize(width: 400, height: 300), zoom: 2)
        #expect(canvas.imageRect == CGRect(x: 160, y: 120, width: 80, height: 60))
        let imagePoint = CGPoint(x: 7.25, y: 18.5)
        #expect(canvas.imagePoint(from: canvas.viewPoint(from: imagePoint)) == imagePoint)
        #expect(canvas.imagePoint(from: .zero, clamped: true) == .zero)
    }

    @Test
    func testHighestResolutionBitmapRepresentationIsUsed() throws {
        let image = Self.image(width: 40, height: 30)
        let highResolution = Self.image(width: 120, height: 90)
        for representation in highResolution.representations { image.addRepresentation(representation) }
        let document = try AnnotationDocument(image: image)
        #expect(document.source.width == 120)
        #expect(document.source.height == 90)
        #expect(document.imageSize == CGSize(width: 40, height: 30))
    }

    @Test
    func testActionButtonsReceiveFlattenedRetinaImage() throws {
        _ = NSApplication.shared
        var received: [String] = []
        let controller = AnnotationEditorWindowController(image: Self.image()) { action, image in
            switch action {
            case .copy: received.append("copy")
            case .save: received.append("save")
            case .pin: received.append("pin")
            case .ocr: received.append("ocr")
            }
            let bitmap = image.bitmapCGImage!
            #expect(bitmap.width == 80)
            #expect(bitmap.height == 60)
            #expect(Self.rgba(bitmap, 15, 15) == [0, 0, 0, 255])
            #expect(image.representations.count == 1)
        }
        defer { controller.close() }
        let content = try #require(controller.window?.contentView)
        content.layoutSubtreeIfNeeded()
        let scrollView = try #require(content.subviews.compactMap { $0 as? NSScrollView }.first)
        let canvas = try #require(scrollView.documentView as? AnnotationCanvasView)
        var style = AnnotationStyle()
        style.color = .black
        canvas.document.add(Annotation(tool: .redact, start: CGPoint(x: 5, y: 5), end: CGPoint(x: 15, y: 15), style: style))
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews.flatMap { [$0] + descendants($0) }
        }
        let buttons = descendants(content).compactMap { $0 as? NSButton }
        for action in ["copy", "save", "pin", "ocr"] {
            let button = try #require(buttons.first { $0.identifier?.rawValue == "editor.\(action)" })
            button.performClick(nil)
        }
        #expect(received == ["copy", "save", "pin", "ocr"])
    }

    @Test
    func testKeyboardUndoRedoDeleteAndEscape() throws {
        _ = NSApplication.shared
        let document = try AnnotationDocument(image: Self.image())
        let canvas = AnnotationCanvasView(document: document)
        document.onChange = { canvas.refresh() }
        defer { document.onChange = nil }
        document.add(Annotation(tool: .rectangle, start: .zero, end: CGPoint(x: 10, y: 10)))
        func key(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                             timestamp: 0, windowNumber: 0, context: nil, characters: characters,
                             charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        }
        #expect(canvas.performKeyEquivalent(with: key("z", code: 6, modifiers: .command)))
        #expect(document.annotations.isEmpty)
        #expect(canvas.performKeyEquivalent(with: key("z", code: 6, modifiers: [.command, .shift])))
        #expect(document.annotations.count == 1)
        // Number creation selects the newly created annotation without relying on a window.
        canvas.tool = .number
        let click = NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 20, y: 10),
                                       modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                       eventNumber: 0, clickCount: 1, pressure: 1)!
        canvas.mouseDown(with: click)
        #expect(document.annotations.count == 2)
        canvas.keyDown(with: key("\u{7f}", code: 51))
        #expect(document.annotations.count == 1)
        var escaped = false
        canvas.onEscape = { escaped = true }
        canvas.keyDown(with: key("\u{1b}", code: 53))
        #expect(escaped)
    }


    @Test
    func testMouseDrawingMovingAndCancellationCreateWholeUndoSteps() throws {
        _ = NSApplication.shared
        let document = try AnnotationDocument(image: Self.image())
        let canvas = AnnotationCanvasView(document: document)
        document.onChange = { canvas.refresh() }
        defer { document.onChange = nil }
        func mouse(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: canvas.convert(canvas.viewPoint(from: point), to: nil),
                               modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                               eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        canvas.tool = .rectangle
        canvas.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 5, y: 5)))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: 12, y: 12)))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: 15, y: 15)))
        #expect(document.annotations.isEmpty, "An in-progress gesture must not enter undo history")
        canvas.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: 15, y: 15)))
        #expect(document.annotations.count == 1)
        #expect(document.annotations[0].rect == CGRect(x: 5, y: 5, width: 10, height: 10))
        canvas.tool = .select
        canvas.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 10, y: 10)))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: 20, y: 15)))
        canvas.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: 20, y: 15)))
        #expect(document.annotations[0].start == CGPoint(x: 15, y: 10))
        document.undo()
        #expect(document.annotations[0].start == CGPoint(x: 5, y: 5))
        document.undo()
        #expect(document.annotations.isEmpty, "A brush or move gesture should be a single undo operation")
        canvas.tool = .redact
        canvas.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 2, y: 2)))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: 20, y: 20)))
        canvas.cancelOperation(nil)
        canvas.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: 20, y: 20)))
        #expect(document.annotations.isEmpty)
        #expect(document.canRedo, "Cancelling a gesture must preserve existing redo history")
    }

    @Test
    func testPNGEncodingContainsFlattenedRedactionPixels() throws {
        let document = try AnnotationDocument(image: Self.image())
        var style = AnnotationStyle()
        style.color = .black
        document.add(Annotation(tool: .redact, start: CGPoint(x: 3, y: 3), end: CGPoint(x: 20, y: 20), style: style))
        let data = try #require(document.renderedImage().pngData)
        #expect(Array(data.prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10])
        let decoded = try #require(NSBitmapImageRep(data: data))
        #expect(decoded.pixelsWide == 80)
        #expect(decoded.pixelsHigh == 60)
        var pixel = [Int](repeating: 0, count: decoded.samplesPerPixel)
        decoded.getPixel(&pixel, atX: 10, y: 10)
        #expect(Array(pixel.prefix(3)) == [0, 0, 0])
        decoded.getPixel(&pixel, atX: 50, y: 50)
        #expect(Array(pixel.prefix(3)) == [255, 255, 255])
    }

    @Test
    func testCachedPreviewShrinks24MPImageWhileExportKeepsNativePixels() throws {
        let context = try #require(CGContext(data: nil, width: 6000, height: 4000, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 6000, height: 4000))
        // A single source pixel outside the annotations must survive native export.
        context.setFillColor(NSColor.black.cgColor)
        context.fill(CGRect(x: 5000, y: 499, width: 1, height: 1))
        let source = try #require(context.makeImage())
        let logicalSize = CGSize(width: 3000, height: 2000)
        let document = try AnnotationDocument(image: NSImage(cgImage: source, size: logicalSize))
        let cachedSource = document.previewSource
        #expect(cachedSource.width == 2400)
        #expect(cachedSource.height == 1600)
        #expect(cachedSource.width * cachedSource.height <= 4_000_000)
        #expect(document.imageSize == logicalSize)

        var style = AnnotationStyle()
        style.color = .black
        let annotation = Annotation(tool: .redact, start: CGPoint(x: 300, y: 200),
                                    end: CGPoint(x: 600, y: 400), style: style)
        // Draft previews use the same image coordinates as committed annotations.
        let draft = try document.previewImage(annotations: [annotation])
        let draftBitmap = try #require(draft.bitmapCGImage)
        #expect(draft.size == logicalSize)
        #expect(draftBitmap.width == 2400)
        #expect(draftBitmap.height == 1600)
        #expect(Self.rgba(draftBitmap, 360, 240) == [0, 0, 0, 255])
        #expect(Self.rgba(draftBitmap, 100, 100) == [255, 255, 255, 255])
        document.add(annotation)
        let preview = try document.previewImage()
        #expect(preview.size == logicalSize)
        #expect(preview.bitmapCGImage?.width == 2400)
        #expect(document.previewSource === cachedSource, "Edits and repeated previews must reuse the cached source")
        let exported = try document.renderedImage()
        let fullBitmap = try #require(exported.bitmapCGImage)
        #expect(exported.size == logicalSize)
        #expect(fullBitmap.width == 6000)
        #expect(fullBitmap.height == 4000)
        #expect(Self.rgba(fullBitmap, 900, 600) == [0, 0, 0, 255])
        #expect(Self.rgba(fullBitmap, 100, 100) == [255, 255, 255, 255])
        #expect(Self.rgba(fullBitmap, 5000, 3500) == [0, 0, 0, 255], "Export must retain single-pixel source details")
        #expect(Self.rgba(fullBitmap, 5001, 3500) == [255, 255, 255, 255])
    }

}

extension EditorTests {
    @Test func recropPreservesUndoRedoAndAnchorsPenToScreen() throws {
        let document = try AnnotationDocument(image: Self.image())
        let p = CGPoint(x: 10, y: 12)
        document.add(Annotation(tool: .pen, start: p, points: [p]))
        document.add(Annotation(tool: .text, start: p, text: "重点 A"))
        document.undo()
        let old = CGRect(x: 12, y: 28, width: 40, height: 30)
        let new = CGRect(x: 10, y: 30, width: 40, height: 30)
        let recropped = try document.recropped(to: Self.image(), from: old, to: new)
        #expect(recropped.annotations.first?.points == [CGPoint(x: 12, y: 14)])
        recropped.redo()
        #expect(recropped.annotations.last?.text == "重点 A")
        #expect(recropped.annotations.last?.start == CGPoint(x: 12, y: 14))
        recropped.undo(); recropped.undo()
        #expect(recropped.annotations.isEmpty)
        #expect(document.annotations.first?.start == p)
    }

    @Test func effectsLeaveRawPixelsAloneUnlessEnabled() throws {
        let name = "test.effects.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let image = Self.image()
        let unchanged = try CaptureEffects(framed: false, defaults: defaults).apply(to: image)
        #expect(unchanged === image)
        defaults.set(8.0, forKey: "captureRadius")
        let rounded = try #require(CaptureEffects(framed: false, defaults: defaults).apply(to: image).bitmapCGImage)
        #expect(rounded.width == 80 && rounded.height == 60)
        #expect(Self.rgba(rounded, 0, 0)[3] == 0)
        #expect(Self.rgba(rounded, 40, 30)[3] == 255)
        defaults.set(true, forKey: "captureShadow")
        defaults.set(5.0, forKey: "shadowSize")
        let shadow = try #require(CaptureEffects(framed: false, defaults: defaults).apply(to: image).bitmapCGImage)
        #expect(shadow.width == 120 && shadow.height == 100)
    }

    @Test func framedImageRetainsRetinaScaleAndOrientation() throws {
        let name = "test.framed.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(10.0, forKey: "framePadding")
        let image = Self.image(pixel: { _, y in y < 30 ? [255, 0, 0, 255] : [0, 0, 255, 255] })
        let result = try CaptureEffects(framed: true, defaults: defaults).apply(to: image)
        #expect(result.size == CGSize(width: 60, height: 80))
        let pixels = try #require(result.bitmapCGImage)
        #expect(pixels.width == 120 && pixels.height == 160)
        #expect(Self.rgba(pixels, 60, 90) == [255, 0, 0, 255])
        #expect(Self.rgba(pixels, 60, 120) == [0, 0, 255, 255])
    }
}

extension EditorTests {
    @Test func regionModesRequireExplicitConfirmationOrRouteDirectly() throws {
        _ = NSApplication.shared
        let cases: [(RegionSelectionController.Mode, CaptureOutput?)] = [
            (.standard, nil), (.framed, nil), (.quick, .copy), (.ocr, .ocr), (.translate, .translate), (.scrolling, .scrolling)
        ]
        let image = Self.image(width: 1600, height: 800, logicalSize: CGSize(width: 800, height: 400))
        for (mode, immediate) in cases {
            let view = SelectionView(frame: CGRect(origin: .zero, size: image.size), image: image, windows: [], mode: mode)
            var outputs: [SelectionView.Result] = []
            view.onFinish = { if let result = $0 { outputs.append(result) } }
            func event(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                                   windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            view.mouseDown(with: event(.leftMouseDown, CGPoint(x: 340, y: 250)))
            view.mouseDragged(with: event(.leftMouseDragged, CGPoint(x: 40, y: 100)))
            view.mouseUp(with: event(.leftMouseUp, CGPoint(x: 40, y: 100)))
            if immediate == nil {
                #expect(outputs.isEmpty)
                let canvas = try #require(view.canvas)
                var style = AnnotationStyle(); style.color = .black
                canvas.document.add(Annotation(tool: .redact, start: .zero, end: CGPoint(x: 20, y: 20), style: style))
                let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                       context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
                #expect(view.handleKey(key))
            }
            #expect(outputs.count == 1)
            let result = try #require(outputs.first)
            #expect(result.output == (immediate ?? .copy))
            #expect(result.region == CGRect(x: 40, y: 100, width: 300, height: 150))
            let pixels = try #require(result.image.bitmapCGImage)
            #expect(pixels.width == 600 && pixels.height == 300)
            if immediate == nil { #expect(Self.rgba(pixels, 10, 10) == [0, 0, 0, 255]) }
        }
    }
}

extension EditorTests {
    @Test func editableToolPreferencesRemainCompleteAndUnique() {
        let all = AnnotationTool.allCases
        let reordered = AnnotationTool.ordered("pen,arrow,pen,unknown")
        #expect(reordered.prefix(2) == [.pen, .arrow])
        #expect(reordered.count == all.count && Set(reordered) == Set(all))
        let keys = AnnotationTool.bindings("a,a,t")
        #expect(Set(keys.values).count == all.count)
        #expect(keys.values.allSatisfy { !AnnotationTool.reservedKeys.contains(Character($0)) })
    }
    @Test func highlightSpotlightAndMagnifierRespectRedactions() throws {
        let document = try AnnotationDocument(image: Self.image())
        let start = CGPoint(x: 10, y: 5), end = CGPoint(x: 30, y: 25)
        var style = AnnotationStyle(); style.color = .red
        document.add(Annotation(tool: .highlight, start: start, end: end, style: style))
        let highlighted = try #require(document.renderedImage().bitmapCGImage)
        #expect(Self.rgba(highlighted, 40, 30)[1] < 220)
        document.add(Annotation(tool: .spotlight, start: start, end: end))
        let spotlight = try #require(document.renderedImage().bitmapCGImage)
        #expect(Self.rgba(spotlight, 1, 1)[0] < 150)
        #expect(Self.rgba(spotlight, 40, 30) == Self.rgba(highlighted, 40, 30))
        style.color = .black; style.opacity = 0.1
        document.add(Annotation(tool: .redact, start: start, end: end, style: style))
        document.add(Annotation(tool: .magnifier, start: start, end: end))
        let result = try #require(document.renderedImage().bitmapCGImage)
        #expect(Self.rgba(result, 40, 30) == [0, 0, 0, 255])
    }
    @Test func standardResolutionFilesUseLogicalSizeWithoutChangingSource() throws {
        let name = "test.export.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: "standardResolution")
        let source = Self.image()
        for ext in ["png", "jpg", "tiff"] {
            let data = try ImageFileService.encoded(source, ext: ext, defaults: defaults)
            let decoded = try #require(NSBitmapImageRep(data: data))
            #expect(decoded.pixelsWide == 40 && decoded.pixelsHigh == 30)
        }
        #expect(source.bitmapCGImage?.width == 80)
    }
    @Test func imageFormatsAndColorTemplates() throws {
        for ext in ["png", "jpg", "tiff"] {
            let data = try ImageFileService.encoded(Self.image(), ext: ext)
            let decoded = try #require(NSBitmapImageRep(data: data))
            #expect(decoded.pixelsWide == 80 && decoded.pixelsHigh == 60)
        }
        let code = ColorCode(NSColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 1), space: .sRGB)
        #expect(code.name == "橙色")
        #expect(code.formatted("{hex}: {r}/{g}/{b}") == "#FF8000: 255/128/0")
    }
    @Test func deviceFramesAddOnlyOuterPixels() throws {
        let name = "test.device.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(0, forKey: "framePadding")
        for kind in ["desktop", "laptop"] {
            defaults.set(kind, forKey: "frameKind")
            let image = try CaptureEffects(framed: true, defaults: defaults).apply(to: Self.image())
            let pixels = try #require(image.bitmapCGImage)
            #expect(pixels.width == (kind == "desktop" ? 132 : 260))
            #expect(Self.rgba(pixels, pixels.width / 2, 48) == [255, 255, 255, 255])
        }
    }
}
