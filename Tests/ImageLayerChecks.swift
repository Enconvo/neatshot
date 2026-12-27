import Cocoa
import UniformTypeIdentifiers

/// Combining images: picture layers, what they keep and refuse, how they're drawn and turned, and adding, dropping,
/// moving and resizing them in the editor, where the canvas grows to take them in.
func runImageLayerChecks() throws {
    try runImageLayerModelChecks()
    try runImageLayerRenderChecks()
    try runImageLayerCanvasChecks()
    try runImageLayerEditorChecks()
}

/// `width`×`height` pixels: red over blue, so a picture drawn upside down or turned shows it.
private func twoTone(width: Int = 80, height: Int = 40) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
    context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); context.fill(CGRect(x: 0, y: height / 2, width: width, height: height - height / 2))
    return context.makeImage()!
}

/// A light gray capture of `size` points at 2×, red in its top-left corner (20×10 points).
private func layerCapture(_ size: NSSize = NSSize(width: 200, height: 150)) throws -> CaptureDocument {
    let width = Int(size.width) * 2, height = Int(size.height) * 2
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(gray: 0.9, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); context.fill(CGRect(x: 0, y: height - 20, width: 40, height: 20))
    return try CaptureDocument(image: context.makeImage()!, logicalSize: size, title: "Combined")
}

private func encoded(_ image: CGImage, as type: UTType, orientation: Int? = nil) -> Data {
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, orientation.map { [kCGImagePropertyOrientation: $0] as CFDictionary })
    CGImageDestinationFinalize(destination)
    return data as Data
}

private func isColor(_ color: NSColor?, _ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> Bool {
    guard let color = color?.usingColorSpace(.sRGB), color.alphaComponent > 0.9 else { return false }
    return abs(color.redComponent - red) < 0.1 && abs(color.greenComponent - green) < 0.1 && abs(color.blueComponent - blue) < 0.1
}

private func runImageLayerModelChecks() throws {
    let png = pngData(twoTone())
    check(ImageLayer.layerData(from: png) == png && ImageLayer.pixelSize(of: png) == CGSize(width: 80, height: 40), "an upright PNG is kept as it is")
    let jpeg = encoded(twoTone(), as: .jpeg)
    let fromJPEG = ImageLayer.layerData(from: jpeg)
    check(ImageLayer.pixelSize(of: jpeg) == nil && fromJPEG.flatMap(ImageLayer.pixelSize) == CGSize(width: 80, height: 40),
          "a JPEG is kept as a PNG of the same size: a layer holds nothing but PNG")
    let sideways = ImageLayer.layerData(from: encoded(twoTone(), as: .jpeg, orientation: 6))
    check(sideways.flatMap(ImageLayer.pixelSize) == CGSize(width: 40, height: 80), "a photo taken sideways is kept upright")
    let tiff = ImageLayer.layerData(from: NSBitmapImageRep(cgImage: twoTone()).tiffRepresentation!)
    check(tiff.flatMap(ImageLayer.pixelSize) == CGSize(width: 80, height: 40), "a TIFF is kept as a PNG")
    let wide = pngData(twoTone(width: ImageLayer.maxSide + 400, height: 20))
    let scaled = ImageLayer.layerData(from: wide).flatMap(ImageLayer.pixelSize)
    check(ImageLayer.pixelSize(of: wide) == nil && scaled.map { $0.width == CGFloat(ImageLayer.maxSide) && $0.height < 20 } == true,
          "a picture wider than \(ImageLayer.maxSide) pixels is scaled down to it")
    check(ImageLayer.layerData(from: Data("not a picture".utf8)) == nil && ImageLayer.pixelSize(of: Data(png.prefix(12))) == nil,
          "anything that isn't a picture is refused")

    // As large as its pixels are on the capture, and no larger than the room given, centered where it's put.
    let item = ImageLayer.item(png, centeredAt: NSPoint(x: 100, y: 80), pixelsPerPoint: 2, limit: NSSize(width: 1000, height: 1000))
    check(item?.tool == .image && item?.boundingRect == NSRect(x: 80, y: 70, width: 40, height: 20), "a layer is placed at its size on a 2× capture")
    let fitted = ImageLayer.item(png, centeredAt: NSPoint(x: 100, y: 80), pixelsPerPoint: 1, limit: NSSize(width: 40, height: 40))
    check(fitted?.boundingRect.size == NSSize(width: 40, height: 20), "a layer larger than the room it's given shrinks, keeping its shape")
    check(ImageLayer.item(jpeg, centeredAt: .zero, pixelsPerPoint: 1, limit: NSSize(width: 100, height: 100)) == nil, "only a layer's own PNG makes a layer")
    check(AnnotationTool.image.title == L("Image") && !AnnotationTool.image.supportsColorSelection && AnnotationTool.image.isRegion,
          "a picture layer is a region without a color")

    // Saved with its picture; a project with anything else in its place doesn't open.
    let encoder = JSONEncoder(), decoder = JSONDecoder()
    let layer = item!
    let reopened = try decoder.decode(AnnotationItem.self, from: encoder.encode(layer))
    check(reopened.image == png && reopened.boundingRect == layer.boundingRect, "a layer is saved with its picture")
    var swapped = layer; swapped.image = jpeg
    var empty = layer; empty.image = nil
    check((try? decoder.decode(AnnotationItem.self, from: encoder.encode(swapped))) == nil
          && (try? decoder.decode(AnnotationItem.self, from: encoder.encode(empty))) == nil,
          "a layer whose picture isn't a PNG, or is missing, is refused")
    var stray = AnnotationItem(tool: .rectangle, color: .red, size: .medium, startPoint: .zero, endPoint: NSPoint(x: 20, y: 20))
    stray.image = png
    check(try decoder.decode(AnnotationItem.self, from: encoder.encode(stray)).image == nil, "only a picture layer reads a picture")

    var document = try layerCapture()
    document.annotations = [layer]
    let file = TestEnv.temporary.appendingPathComponent("layers-\(UUID().uuidString).enshot")
    try document.write(to: file)
    let read = try CaptureDocument.read(from: file)
    check(read.annotations.first?.tool == .image && read.annotations.first?.image == png, "a project with a picture layer opens again")
    try? FileManager.default.removeItem(at: file)
}

private func runImageLayerRenderChecks() throws {
    var document = try layerCapture()
    // 40×20 points, from (80, 65) up to (120, 85): 160…240 across and 130…170 down in the 2× export.
    document.annotations = [ImageLayer.item(pngData(twoTone()), centeredAt: NSPoint(x: 100, y: 75), pixelsPerPoint: 2,
                                            limit: NSSize(width: 1000, height: 1000))!]
    let raster = TestRaster(try document.renderedCGImage())!
    check(raster.width == 400 && isColor(raster.colorAt(x: 200, y: 135), 1, 0, 0) && isColor(raster.colorAt(x: 200, y: 165), 0, 0, 1),
          "a layer is drawn upright, its top at the top")
    check(isColor(raster.colorAt(x: 200, y: 125), 0.9, 0.9, 0.9) && isColor(raster.colorAt(x: 155, y: 150), 0.9, 0.9, 0.9)
          && isColor(raster.colorAt(x: 162, y: 160), 0, 0, 1), "a layer covers its own rectangle and no more")

    // Turned with the capture: its top goes right with a right turn, and it's a new layer (drawn afresh).
    let original = document.annotations[0]
    let made = CaptureDocument.turnedPixels(document.basePixels!, .right)!
    document.apply(.right, pixels: made.pixels, png: made.png)
    try document.validate()
    let turned = document.annotations[0]
    check(turned.boundingRect.size == NSSize(width: 20, height: 40) && turned.image.flatMap(ImageLayer.pixelSize) == CGSize(width: 40, height: 80)
          && turned.id != original.id, "a layer turns with the capture, its picture too")
    let box = turned.boundingRect, turnedRaster = TestRaster(try document.renderedCGImage())!
    let middle = Int((document.logicalSize.height - box.midY) * 2)
    check(isColor(turnedRaster.colorAt(x: Int((box.minX + 5) * 2), y: middle), 0, 0, 1) && isColor(turnedRaster.colorAt(x: Int((box.maxX - 5) * 2), y: middle), 1, 0, 0),
          "a layer turned right shows its top on the right")
}

/// Growing the canvas: the capture and everything on it keep their place, and the new room is clear.
private func runImageLayerCanvasChecks() throws {
    var document = try layerCapture()
    let rectangle = AnnotationItem(tool: .rectangle, color: .red, size: .medium, startPoint: NSPoint(x: 10, y: 10), endPoint: NSPoint(x: 50, y: 40))
    document.annotations = [rectangle]
    document.crop = CGRect(x: 0, y: 0, width: 100, height: 100)
    let bounds = CGRect(x: -20, y: -10, width: 240, height: 180)
    let grown = CaptureDocument.extendedPixels(document.basePixels!, size: document.logicalSize, to: bounds)!
    document.extend(to: bounds, pixels: grown.pixels, png: grown.png)
    try document.validate()
    check(document.logicalSize == bounds.size && grown.pixels.width == 480 && grown.pixels.height == 360, "the canvas grows at the capture's scale")
    check(document.annotations[0].boundingRect == rectangle.boundingRect.offsetBy(dx: 20, dy: 10) && document.crop == CGRect(x: 20, y: 10, width: 100, height: 100),
          "annotations and the crop keep their place on the capture")
    let raster = TestRaster(grown.pixels)!
    // The capture's top-left corner: 20 points in, 20 points down (the canvas reaches 20 above it).
    check(isColor(raster.colorAt(x: 42, y: 42), 1, 0, 0) && (raster.colorAt(x: 38, y: 42)?.alphaComponent ?? 1) == 0
          && (raster.colorAt(x: 42, y: 38)?.alphaComponent ?? 1) == 0, "the capture keeps its pixels, and the new room is clear")
    check(CaptureDocument.extendedPixels(document.basePixels!, size: document.logicalSize, to: CGRect(x: 0, y: 0, width: 80_000, height: 100)) == nil,
          "a canvas can't grow past the size a capture may have")
}

/// A drop onto the editor, as AppKit hands it over.
private final class LayerDrop: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingLocation: NSPoint
    let draggingSource: Any?
    let draggingDestinationWindow: NSWindow?
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    init(_ pasteboard: NSPasteboard, at location: NSPoint, in window: NSWindow, from source: Any? = nil) {
        draggingPasteboard = pasteboard; draggingLocation = location; draggingDestinationWindow = window; draggingSource = source
    }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSequenceNumber: Int { 1 }
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}
}

private func runImageLayerEditorChecks() throws {
    let document = try layerCapture()
    let controller = ProjectEditorController(document: document)
    let canvas = controller.canvas, window = controller.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.makeKeyAndOrderFront(nil)
    window.layoutIfNeeded()
    controller.selectInspector(.annotate)
    let content = window.contentView!
    func mouse(_ type: NSEvent.EventType, _ point: NSPoint) {
        let local = canvas.convert(point, to: nil)
        let event = mouseEvent(type, local.x, local.y, window: window)
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        default: canvas.mouseUp(with: event)
        }
    }
    func drag(_ from: NSPoint, _ to: NSPoint) {
        mouse(.leftMouseDown, from)
        mouse(.leftMouseDragged, NSPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2))
        mouse(.leftMouseDragged, to)
        mouse(.leftMouseUp, to)
    }
    let add = content.descendant("editor.layers.addImage", as: NSButton.self)
    check(add?.isHiddenOrHasHiddenAncestor == false && add?.accessibilityLabel() == L("Add Image…"), "the Layers list offers Add Image…, named for VoiceOver")

    // A picture copied from another app: one layer, centered, selected, one undo step.
    let board = NSPasteboard(name: NSPasteboard.Name("ENShotTests-layers-" + UUID().uuidString))
    defer { board.releaseGlobally() }
    board.clearContents()
    board.setData(NSBitmapImageRep(cgImage: twoTone()).tiffRepresentation!, forType: .tiff)
    check(ImageLayer.canRead(board) && canvas.addImages(ImageLayer.layers(from: board)), "a copied picture is added as a layer")
    let pasted = canvas.document.annotations.last
    check(pasted?.tool == .image && pasted?.boundingRect == NSRect(x: 80, y: 65, width: 40, height: 20) && canvas.selectedItem?.id == pasted?.id,
          "a pasted layer sits at the middle of the capture, selected")
    check(canvas.undoManager?.undoActionName == L("Add Image") && content.descendant("editor.style.size", as: NSSegmentedControl.self)?.isHiddenOrHasHiddenAncestor == true,
          "adding is named for Undo, and a selected picture has no stroke size")
    try snapshot(controller, name: "editor-image-layer")
    window.makeKeyAndOrderFront(nil)
    canvas.undo()
    check(canvas.document.annotations.isEmpty, "undo takes the picture away")
    canvas.redo()

    // Two image files, as from Finder: one step, each a little down and to the right of the one before.
    let files = (0..<2).map { TestEnv.temporary.appendingPathComponent("layer-\($0)-\(UUID().uuidString).png") }
    for file in files { try pngData(twoTone()).write(to: file) }
    let text = TestEnv.temporary.appendingPathComponent("notes-\(UUID().uuidString).txt")
    try Data("notes".utf8).write(to: text)
    defer { for file in files + [text] { try? FileManager.default.removeItem(at: file) } }
    board.clearContents()
    board.writeObjects([text as NSURL])
    check(!ImageLayer.canRead(board) && ImageLayer.layers(from: board).isEmpty, "a file that isn't a picture isn't offered as one")
    board.clearContents()
    board.writeObjects(files.map { $0 as NSURL })
    check(canvas.addImages(ImageLayer.layers(from: board)) && canvas.document.annotations.count == 3, "image files are added as layers")
    let pair = canvas.document.annotations.suffix(2).map(\.boundingRect)
    check(pair.count == 2 && pair[1].minX - pair[0].minX == 24 && pair[0].minY - pair[1].minY == 24, "several pictures are fanned out so each shows")
    canvas.undo()
    check(canvas.document.annotations.count == 1, "one undo takes all the pictures added together")

    // Dropped: where it lands. Not a drag from the editor's own window, such as the capture dragged out of it.
    let spot = canvas.convert(NSPoint(x: 150, y: 100), to: nil)
    let own = LayerDrop(board, at: spot, in: window, from: canvas)
    check(canvas.draggingEntered(own) == [] && !canvas.performDragOperation(own), "a drag from the editor itself isn't taken")
    let drop = LayerDrop(board, at: spot, in: window)
    check(canvas.draggingEntered(drop) == .copy && canvas.performDragOperation(drop), "dropped pictures are taken")
    check(canvas.document.annotations.count == 3 && canvas.document.annotations[1].boundingRect == NSRect(x: 130, y: 90, width: 40, height: 20),
          "dropped pictures are placed where they were dropped")
    canvas.undo()

    // Resizing keeps a picture's shape.
    canvas.tool = nil
    canvas.select(pasted?.id)
    drag(NSPoint(x: 120, y: 65), NSPoint(x: 150, y: 63))
    let resized = canvas.selectedItem?.boundingRect
    check(resized.map { abs($0.width / $0.height - 2) < 0.01 && $0.width > 40 && $0.minX == 80 && $0.maxY == 85 } == true,
          "dragging a corner resizes a picture, keeping its shape (\(resized.map { "\($0)" } ?? "none"))")
    canvas.undo()

    // Moved past the edge, the canvas grows to take it in; undo gives the capture its size back.
    drag(NSPoint(x: 100, y: 75), NSPoint(x: 190, y: 145))
    check(canvas.document.logicalSize == NSSize(width: 210, height: 155) && canvas.frame.size == canvas.document.logicalSize
          && canvas.document.basePixels?.width == 420 && canvas.selectedItem?.boundingRect == NSRect(x: 170, y: 135, width: 40, height: 20),
          "a picture moved past the edge grows the canvas (\(canvas.document.logicalSize))")
    canvas.undo()
    check(canvas.document.logicalSize == document.logicalSize && canvas.document.basePNG == document.basePNG
          && canvas.document.annotations.first?.boundingRect == pasted?.boundingRect, "undo gives the capture its size back")

    // Added past the left and bottom: everything moves over with the capture.
    let below = ImageLayer.layers(from: board).first!
    check(canvas.addImages([below], at: NSPoint(x: 5, y: 5)) && canvas.document.logicalSize == NSSize(width: 215, height: 155)
          && canvas.document.annotations.first?.boundingRect == pasted?.boundingRect.offsetBy(dx: 15, dy: 5)
          && canvas.document.annotations.last?.boundingRect == NSRect(x: 0, y: 0, width: 40, height: 20),
          "a picture added past the bottom-left corner grows the canvas there, and the capture keeps its layers")
    canvas.undo()
    check(canvas.document.logicalSize == document.logicalSize && canvas.document.annotations.count == 1, "undo shrinks it back")

    // Turned with the capture, the picture stays selected.
    canvas.select(canvas.document.annotations.first?.id)
    canvas.keyDown(with: keyEvent("r", code: 15, window: window, modifiers: .command))
    check(canvas.document.logicalSize == NSSize(width: 150, height: 200) && canvas.selectedItem?.tool == .image
          && canvas.selectedItem?.image.flatMap(ImageLayer.pixelSize) == CGSize(width: 40, height: 80), "⌘R turns a picture with the capture, and it stays selected")
    canvas.undo()
    check(canvas.document.annotations.first?.image == pasted?.image, "undo turns the picture back")
    window.orderOut(nil)
}
