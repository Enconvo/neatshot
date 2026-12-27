import Cocoa

func runAppWindowChecks() {
    let center = NotificationCenter()
    var policies: [NSApplication.ActivationPolicy] = []
    let windows = AppWindows(center: center) { policies.append($0) }
    func window() -> NSWindow {
        let result = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 400, height: 300),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        result.isReleasedWhenClosed = false
        return result
    }
    let first = window(), second = window()
    defer { first.close(); second.close() }
    windows.prepareToShow(first); first.orderFrontRegardless()
    windows.prepareToShow(second); second.orderFrontRegardless()
    windows.prepareToShow(second)
    check(policies == [.regular], "opening several work windows shows the Dock once without counting repeated shows")
    first.orderOut(nil)
    center.post(name: NSWindow.willCloseNotification, object: first)
    check(policies == [.regular], "closing one work window leaves the other in the Dock")
    second.orderOut(nil)
    center.post(name: NSApplication.didUpdateNotification, object: NSApp)
    check(policies.last == .accessory, "hiding the last work window restores menu-bar mode")
    windows.prepareToShow(first); first.orderFrontRegardless()
    windows.prepareToShow(second); second.orderFrontRegardless()
    center.post(name: NSWindow.didBecomeKeyNotification, object: first)
    check(windows.mostRecentWindow === first && windows.reopen(), "a Dock reopen selects the most recently used editor")
    first.orderOut(nil); second.orderOut(nil)
    windows.refresh()
    check(!windows.reopen() && policies.last == .accessory, "hidden work windows are not unexpectedly reopened by the Dock")
    windows.forget(first); windows.forget(second)
    windows.prepareToShow(first); first.orderFrontRegardless()
    windows.prepareToHideTemporarily(first); first.orderOut(nil)
    center.post(name: NSApplication.didUpdateNotification, object: NSApp)
    check(policies.last == .regular && windows.mostRecentWindow === first,
          "temporarily hiding the screenshot's destination keeps its Dock policy and reopen target steady")
    windows.prepareToShow(first); first.orderFrontRegardless(); first.orderOut(nil)
    windows.refresh()
    check(policies.last == .accessory, "showing the editor again releases its temporary presence")
    windows.prepareToHideTemporarily(first)
    windows.forget(first)
    check(policies.last == .accessory, "closing a temporarily hidden destination releases its Dock presence")
}

func runEditorInsertionChecks() throws {
    let originalCapture = ProjectEditorController.captureImage
    defer { ProjectEditorController.captureImage = originalCapture }
    var reply: ((Result<CaptureDocument?, Error>) -> Void)?
    var requests = 0
    ProjectEditorController.captureImage = { requests += 1; reply = $0; return true }
    let document = try TestEnv.document(title: "Insert a screenshot", annotations: [])
    let editor = ProjectEditorController(document: document)
    let window = editor.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.makeKeyAndOrderFront(nil)
    defer { window.close() }
    let key = keyEvent("i", code: 34, window: window, modifiers: [.command, .shift])
    check(window.performKeyEquivalent(with: key) && !window.isVisible && requests == 1,
          "⌘⇧I hides the editor and starts one screenshot insertion")
    editor.insertScreenshot()
    check(requests == 1, "another insertion cannot replace the pending editor request")
    reply?(.success(nil))
    check(window.isVisible && editor.canvas.document.id == document.id && editor.canvas.document.annotations.isEmpty,
          "cancel returns to the same editor with its document untouched")
    editor.insertScreenshot()
    let inserted = try TestEnv.document(title: "New screenshot", annotations: [])
    reply?(.success(inserted))
    let deadline = Date(timeIntervalSinceNow: 10)
    while editor.canvas.document.annotations.isEmpty && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
    check(window.isVisible && editor.canvas.document.id == document.id && editor.canvas.document.annotations.last?.tool == .image,
          "a captured screenshot becomes a selected image layer in the original editor")
    editor.canvas.undo()
    check(editor.canvas.document.annotations.isEmpty, "inserting a screenshot can be undone in one step")
    editor.insertScreenshot()
    let staleReply = reply
    window.close()
    staleReply?(.success(inserted))
    check(!window.isVisible && editor.canvas.document.annotations.isEmpty, "a late capture cannot reopen a closed editor or change its document")
    ProjectEditorController.captureImage = { _ in false }
    let refused = ProjectEditorController(document: document)
    refused.window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    refused.window?.orderFrontRegardless()
    refused.insertScreenshot()
    check(refused.window?.isVisible == true, "a busy coordinator or missing permission restores the editor immediately")
    refused.window?.close()
}
