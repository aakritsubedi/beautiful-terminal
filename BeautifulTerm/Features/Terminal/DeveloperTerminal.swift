import AppKit
import SwiftTerm

final class DeveloperTerminal: TerminalView {
    weak var session: TerminalSession?
    private var mouseMonitor: Any?
    private var anchor: (Int, Int)?
    private var rectangle = CAShapeLayer()
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor); self.mouseMonitor = nil
        }
        guard window != nil else { return }
        registerForDraggedTypes([.fileURL])
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [
            .leftMouseDown,
            .leftMouseDragged,
            .leftMouseUp,
        ]) { [weak self] event in
            MainActor.assumeIsolated { self?.mouse(event) == true } ? nil : event
        }
    }

    func mouse(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, let session, let content = window.contentView else { return false }
        let point = convert(event.locationInWindow, from: nil)
        let hit = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow)
        guard anchor != nil || hit === self || hit?.isDescendant(of: self) == true else { return false }
        let term = getTerminal()
        let h = max(1, caretFrame.height), w = max(1, caretFrame.width)
        let x = max(0, min(term.cols - 1, Int(point.x / w))), y = max(
            0,
            min(term.rows - 1, Int((bounds.height - point.y) / h))
        )
        if event.type == .leftMouseDown {
            session.owner?.selection = .session(session.id)
            window.makeFirstResponder(self)
            if event.modifierFlags.contains(.option), !term.isCurrentBufferAlternate {
                anchor = (x, y)
                wantsLayer = true
                layer?.addSublayer(rectangle)
            }
        }
        if let (a, b) = anchor {
            let left = min(a, x), right = max(a, x) + 1, top = min(b, y), bottom = max(b, y) + 1
            rectangle.fillColor = NSColor.selectedTextBackgroundColor.withAlphaComponent(0.4).cgColor
            rectangle.path = CGPath(
                rect: CGRect(x: CGFloat(left) * w, y: bounds.height - CGFloat(bottom) * h, width: CGFloat(right - left) * w,
                             height: CGFloat(bottom - top) * h),
                transform: nil
            )
            if event.type == .leftMouseUp {
                copyString((top ..< bottom).compactMap { term.getLine(row: $0)?.translateToString(
                    startCol: left,
                    endCol: right
                ) }.joined(separator: "\n"))
                anchor = nil
                rectangle.removeFromSuperlayer()
            }
            return true
        }
        if event.type == .leftMouseUp {
            if event.modifierFlags.contains(.command), let line = term.getLine(row: y)?.translateToString(trimRight: true),
               openToken(
                   line,
                   x
               )
            {
                return true
            }
            if UserDefaults.standard.bool(forKey: "copySelection"), let text = getSelection(),
               !text.isEmpty
            {
                copyString(text)
            }
        }
        return false
    }

    func openToken(_ line: String, _ column: Int) -> Bool {
        guard column < line.count else { return false }
        let left = line.prefix(column).reversed().prefix { !$0.isWhitespace }.reversed()
        let right = line.dropFirst(column).prefix { !$0.isWhitespace }
        let token = (String(left) + String(right)).trimmingCharacters(in: CharacterSet(charactersIn: "()[]\"',;"))
        if let url = LocalLink.url(token) {
            return NSWorkspace.shared.open(url)
        }
        guard session?.isLocal == true, session?.systemArguments == nil, let cwd = session?.cwd,
              !token.isEmpty else { return false }
        let fields = token.split(separator: ":")
        guard let name = fields.first else { return false }
        let file = URL(
            fileURLWithPath: (String(name) as NSString).expandingTildeInPath,
            relativeTo: URL(fileURLWithPath: cwd, isDirectory: true)
        ).standardizedFileURL
        guard FileManager.default.fileExists(atPath: file.path) else { return false }
        let suffix = fields.dropFirst().prefix(2).compactMap { Int($0).map { ":\($0)" } }.joined()
        LocalLink.open(file, suffix: suffix)
        return true
    }

    override func paste(_: Any) {
        guard var text = NSPasteboard.general.string(forType: .string) else { return }
        if UserDefaults.standard.bool(forKey: "trimPaste") {
            while text.last?.isNewline == true {
                text.removeLast()
            }
        }
        if text.contains(where: \.isNewline) || text.contains("\u{1b}") {
            let alert = NSAlert()
            alert.messageText = "Paste into \(session?.locationDescription ?? "terminal")?"
            alert
                .informativeText = "Newlines or control sequences may execute commands immediately.\n\n" +
                String(text.prefix(680)) + (text.count > 680 ? "…" : "")
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Paste")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        session?.sendText(getTerminal().bracketedPasteMode ? "\u{1b}[200~" + text + "\u{1b}[201~" : text)
    }

    override func draggingEntered(_: NSDraggingInfo) -> NSDragOperation {
        .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty, !urls.contains(where: { $0.path.contains(where: \.isNewline) }) else { return false }
        session?.sendText(urls.map { CompletionEngine.shellPath($0.path) }.joined(separator: " "))
        return true
    }

    override func menu(for _: NSEvent) -> NSMenu? {
        window?.makeFirstResponder(self)
        if let session {
            session.owner?.selection = .session(session.id)
        }
        let menu = NSMenu()
        for (name, action) in [
            ("Copy", #selector(copy(_:))),
            ("Paste Plain Text", #selector(paste(_:))),
            ("Select All", #selector(selectAll(_:))),
            ("Copy Directory", #selector(copyPath)),
            ("Reveal Folder in Finder", #selector(revealFolder)),
            ("Open Folder in Editor", #selector(editorFolder)),
            ("Find", #selector(findText)),
        ] {
            menu.addItem(withTitle: name, action: action, keyEquivalent: "").target = self
        }
        return menu
    }

    @objc func copyPath() {
        if let path = session?.cwd {
            copyString(path)
        }
    }

    @objc func revealFolder() {
        session?.owner?.openFolder(reveal: true)
    }

    @objc func editorFolder() {
        session?.owner?.openFolder(reveal: false)
    }

    @objc func findText() {
        session?.showFindBar()
    }
}
