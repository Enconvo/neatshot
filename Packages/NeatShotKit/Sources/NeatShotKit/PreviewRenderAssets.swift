import Cocoa

/// View-owned redaction images. Export uses RenderAssets directly; previews never wait for a large filter.
final class PreviewRenderAssets {
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "ENShot.RedactionPreviews"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()
    /// A redaction image: the mosaic or the blur, at one strength.
    struct Need: Hashable {
        let tool: AnnotationTool
        let strength: RedactionStrength
    }

    var onChange: (() -> Void)?
    private var image: CGImage?
    private var logicalSize = NSSize.zero
    private var seed = UUID()
    private var values = RenderAssets()
    private var resolved = Set<Need>()
    private var operations: [Need: Operation] = [:]
    private var generation = 0
    // An editor's large image (`prepare(_:blurs:)`): blocks for each need, and blurred parts where the blurs are.
    private var blocks: [Need: RedactionBlocks] = [:]
    private var parts: [RedactionStrength: [RedactionImageRep.Part]] = [:]
    private var partOperations: [RedactionStrength: Operation] = [:]
    private var partial = RenderAssets()

    /// What `items` draw with, and the tool about to draw with `strength`.
    static func needs(_ items: [AnnotationItem], tool: AnnotationTool? = nil, strength: RedactionStrength = .medium) -> Set<Need> {
        var needs = Set(items.filter { $0.tool == .mosaic || $0.tool == .blur }.map { Need(tool: $0.tool, strength: $0.strength) })
        if let tool, tool == .mosaic || tool == .blur { needs.insert(Need(tool: tool, strength: strength)) }
        return needs
    }

    /// Where `items` blur, by strength.
    static func blurAreas(_ items: [AnnotationItem]) -> [RedactionStrength: [NSRect]] {
        Dictionary(grouping: items.filter { $0.tool == .blur }, by: \.strength).mapValues { $0.map(\.boundingRect) }
    }

    deinit {
        operations.values.forEach { $0.cancel() }
        partOperations.values.forEach { $0.cancel() }
    }

    /// `seed` shuffles the mosaic and the blur (see `RenderAssets.pixelated`): a document's ID, so the preview matches its exports.
    func reset(image: CGImage?, logicalSize: NSSize, mosaic: NSImage? = nil, seed: UUID = UUID()) {
        generation += 1
        operations.values.forEach { $0.cancel() }
        operations = [:]
        partOperations.values.forEach { $0.cancel() }
        partOperations = [:]
        blocks = [:]
        parts = [:]
        partial = RenderAssets()
        self.image = image
        self.logicalSize = logicalSize
        self.seed = seed
        values = RenderAssets(mosaic: mosaic, blur: nil)
        resolved = mosaic == nil ? [] : [Need(tool: .mosaic, strength: .medium)]
    }

    /// Medium's mosaic and blur, which the capture overlay draws with.
    func isReady(needsMosaic: Bool, needsBlur: Bool) -> Bool {
        isReady(Set([needsMosaic ? Need(tool: .mosaic, strength: .medium) : nil, needsBlur ? Need(tool: .blur, strength: .medium) : nil].compactMap { $0 }))
    }

    func isReady(_ needs: Set<Need>) -> Bool { needs.isSubset(of: resolved) }

    func prepare(needsMosaic: Bool, needsBlur: Bool) -> RenderAssets {
        prepare(Set([needsMosaic ? Need(tool: .mosaic, strength: .medium) : nil, needsBlur ? Need(tool: .blur, strength: .medium) : nil].compactMap { $0 }))
    }

    /// The images ready so far; those still missing are made, and `onChange` says when they're ready.
    func prepare(_ needs: Set<Need>) -> RenderAssets {
        for need in needs { request(need) }
        return values
    }

    /// Over 2 megapixels, made only where they draw: a mosaic from its blocks, and a blur a part at a time around
    /// `blurs`, its blocks showing until each part is ready. Smaller images are made whole (`prepare(_:)`).
    func prepare(_ needs: Set<Need>, blurs: [RedactionStrength: [NSRect]]) -> RenderAssets {
        guard isPartial else { return prepare(needs) }
        for need in needs {
            guard let blocks = blocks[need] else { requestBlocks(need); continue }
            if need.tool == .blur { requestPart(need.strength, blocks: blocks, around: blurs[need.strength] ?? []) }
        }
        return partial
    }

    func isReady(_ needs: Set<Need>, blurs: [RedactionStrength: [NSRect]]) -> Bool {
        guard isPartial else { return isReady(needs) }
        return needs.allSatisfy { need in
            blocks[need] != nil && (need.tool != .blur || (blurs[need.strength] ?? []).allSatisfy { isCovered($0, need.strength) })
        }
    }

    private var isPartial: Bool { image.map { Double($0.width) * Double($0.height) > 2_000_000 } ?? false }

    /// Blurs too thin to draw, or off the image, need no part.
    private func isCovered(_ area: NSRect, _ strength: RedactionStrength) -> Bool {
        let shown = area.intersection(NSRect(origin: .zero, size: logicalSize))
        return shown.width <= 1 || shown.height <= 1 || parts[strength, default: []].contains { $0.frame.contains(shown) }
    }

    private func requestBlocks(_ need: Need) {
        guard operations[need] == nil, let image else { return }
        let scale = CGFloat(image.width) / max(1, logicalSize.width), seed = seed, generation = generation
        let block = need.tool == .mosaic ? need.strength.mosaicBlock * scale : need.strength.blurRadius * scale / 2
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard operation?.isCancelled == false else { return }
            let made = autoreleasepool { RedactionBlocks(image, block: block, seed: seed) }
            DispatchQueue.main.async { [weak self, weak operation] in
                guard let self, self.generation == generation, operation?.isCancelled == false else { return }
                self.operations[need] = nil
                if let made {
                    self.blocks[need] = made
                    self.install(need)
                }
                self.onChange?()
            }
        }
        operations[need] = operation
        Self.queue.addOperation(operation)
    }

    /// A part for the first of `areas` not covered yet, with room around it: moving or growing a blur a little needs no
    /// new one. Parts no blur touches any more are let go.
    private func requestPart(_ strength: RedactionStrength, blocks: RedactionBlocks, around areas: [NSRect]) {
        guard partOperations[strength] == nil, let area = areas.first(where: { !isCovered($0, strength) }), let image else { return }
        let margin = max(200, max(area.width, area.height) / 2)
        let radius = strength.blurRadius * CGFloat(image.width) / max(1, logicalSize.width), size = logicalSize, generation = generation
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard operation?.isCancelled == false else { return }
            let part = autoreleasepool { blocks.blurredPart(radius: radius, around: area.insetBy(dx: -margin, dy: -margin), size: size) }
            DispatchQueue.main.async { [weak self, weak operation] in
                guard let self, self.generation == generation, operation?.isCancelled == false else { return }
                self.partOperations[strength] = nil
                self.parts[strength, default: []].removeAll { kept in !areas.contains { kept.frame.intersects($0) } }
                self.parts[strength, default: []].append(part)
                self.install(Need(tool: .blur, strength: strength))
                self.onChange?()
            }
        }
        partOperations[strength] = operation
        Self.queue.addOperation(operation)
    }

    private func install(_ need: Need) {
        guard let blocks = blocks[need] else { return }
        if need.tool == .mosaic {
            partial.set(mosaic: RedactionImageRep.image(blocks, size: logicalSize), need.strength)
        } else {
            partial.set(blur: RedactionImageRep.image(blocks, size: logicalSize, parts: parts[need.strength] ?? []), need.strength)
        }
    }

    private func request(_ need: Need) {
        guard !resolved.contains(need), operations[need] == nil, let image else { return }
        let size = logicalSize, seed = seed
        func make() -> RenderAssets {
            RenderAssets.make(for: image, logicalSize: size, mosaics: need.tool == .mosaic ? [need.strength] : [],
                              blurs: need.tool == .blur ? [need.strength] : [], seed: seed)
        }
        if Double(image.width) * Double(image.height) <= 2_000_000 {
            finish(need, assets: make())
            return
        }
        let generation = self.generation
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard operation?.isCancelled == false else { return }
            let assets = autoreleasepool { make() }
            DispatchQueue.main.async { [weak self, weak operation] in
                guard let self, self.generation == generation, operation?.isCancelled == false else { return }
                self.finish(need, assets: assets)
                self.operations[need] = nil
                self.onChange?()
            }
        }
        operations[need] = operation
        Self.queue.addOperation(operation)
    }

    private func finish(_ need: Need, assets: RenderAssets) {
        values.merge(assets)
        resolved.insert(need)
    }
}
