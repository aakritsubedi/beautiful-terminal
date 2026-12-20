import SwiftUI
import SwiftTerm

struct FindHit: Equatable, Sendable {
    let row: Int
    let start: Int
    let length: Int
}

enum BufferSearch {
    static let limit = 50000

    static func matches(_ data: Data, query: String, regex: Bool, matchCase: Bool) throws -> [FindHit] {
        guard !query.isEmpty else { return [] }
        let pattern = regex ? query : NSRegularExpression.escapedPattern(for: query)
        let expression = try NSRegularExpression(pattern: pattern, options: matchCase ? [] : [.caseInsensitive])
        var found: [FindHit] = []
        for (row, bytes) in data.split(separator: 10, omittingEmptySubsequences: false).enumerated() {
            try Task.checkCancellation()
            guard !bytes.isEmpty else { continue }
            let line = String(decoding: bytes, as: UTF8.self)
            expression.enumerateMatches(
                in: line,
                options: .reportProgress,
                range: NSRange(location: 0, length: line.utf16.count)
            ) { result, _, stop in
                if Task.isCancelled || found.count >= limit {
                    stop.pointee = true; return
                }
                if let range = result?.range, range.length > 0 {
                    found.append(.init(row: row, start: range.location, length: range.length))
                }
            }
            if found.count >= limit {
                break
            }
        }
        return found
    }
}

@MainActor @Observable final class ScrollbackFind {
    var visible = false
    var query = ""
    var regex = false
    var matchCase = false
    var error = false
    var searching = false
    var hits: [FindHit] = []
    var index = 0
    var top = 0
    var revision = 0
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var worker: Task<[FindHit], Error>?
    @ObservationIgnored private var snapshot = Data()
    weak var session: TerminalSession?

    func open(_ session: TerminalSession) {
        self.session = session
        session.completion.hide()
        top = session.terminalView.getTerminal().buffer.yDisp
        visible = true
        revision += 1
        refresh()
    }

    func close() {
        job?.cancel()
        worker?.cancel()
        snapshot = Data()
        hits = []
        visible = false
        session?.focusTerminal()
    }

    func refresh() {
        guard visible, let session else { return }
        snapshot = session.terminalView.getTerminal().getBufferAsData()
        search()
    }

    func search() {
        job?.cancel()
        worker?.cancel()
        hits = []
        error = false
        searching = !query.isEmpty
        guard searching else { return }
        job = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(110))
            guard let self, !Task.isCancelled else { return }
            let data = snapshot, text = query, useRegex = regex, exact = matchCase
            let task = Task.detached(priority: .userInitiated) {
                try BufferSearch.matches(data, query: text, regex: useRegex, matchCase: exact)
            }
            worker = task
            let result = await task.result
            guard !Task.isCancelled else { return }
            searching = false
            switch result {
            case let .success(list):
                hits = list
                index = max(0, list.count - 1)
                reveal()
            case .failure: error = true
            }
        }
    }

    func move(_ amount: Int) {
        guard !hits.isEmpty else { return }
        index = (index + amount + hits.count) % hits.count
        reveal()
    }

    private func reveal() {
        guard let view = session?.terminalView, hits.indices.contains(index) else { return }
        let term = view.getTerminal()
        if view.canScroll {
            let delta = hits[index].row - term.buffer.yDisp - term.rows / 2
            if delta > 0 {
                view.scrollDown(lines: delta)
            } else if delta < 0 {
                view.scrollUp(lines: -delta)
            }
        }
        top = term.buffer.yDisp
    }
}

struct FindStrip: View {
    @Bindable var find: ScrollbackFind
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find in output", text: $find.query)
                .textFieldStyle(.plain).focused($focused)
                .onSubmit { find.move(NSEvent.modifierFlags.contains(.shift) ? -1 : 1) }
                .onExitCommand { find.close() }
            if find.searching {
                ProgressView().controlSize(.small)
            } else if find.error {
                Text("Invalid regex").foregroundStyle(.red).font(.caption)
            } else if !find.query.isEmpty {
                Text(find.hits
                    .isEmpty ? "0 matches" :
                    "\(find.index + 1) / \(find.hits.count)\(find.hits.count == BufferSearch.limit ? "+" : "")")
                    .monospacedDigit().font(.caption)
            }
            Toggle("Aa", isOn: $find.matchCase).help("Match case")
            Toggle(".*", isOn: $find.regex).help("Regular expression")
            Button { find.move(-1) } label: { Image(systemName: "chevron.up") }.help("Previous match")
            Button { find.move(1) } label: { Image(systemName: "chevron.down") }.help("Next match")
            Button { find.refresh() } label: { Image(systemName: "arrow.clockwise") }.help("Refresh output snapshot")
            Button { find.close() } label: { Image(systemName: "xmark") }.help("Close search")
        }
        .toggleStyle(.button).buttonStyle(.borderless).controlSize(.small)
        .padding(.horizontal, 12).frame(height: 36).background(.regularMaterial)
        .onChange(of: find.revision, initial: true) { focused = true }
        .onChange(of: find.query) { find.search() }
        .onChange(of: find.regex) { find.search() }
        .onChange(of: find.matchCase) { find.search() }
    }
}

struct FindHighlights: View {
    let session: TerminalSession
    var body: some View {
        let find = session.find
        let view = session.terminalView
        let term = view.getTerminal()
        let top = find.top
        let count = session.gridRows
        let width = max(1, view.caretFrame.width)
        let height = max(1, view.caretFrame.height)
        let selected = find.index
        let visible = find.hits.enumerated().filter { $0.element.row >= top && $0.element.row < top + count }
        Canvas { context, _ in
            for (i, hit) in visible {
                let y = hit.row - top
                guard let line = term.getLine(row: y) else { continue }
                let text = line.translateToString(trimRight: true)
                guard let range = Range(NSRange(location: hit.start, length: hit.length), in: text) else { continue }
                let x = text.distance(from: text.startIndex, to: range.lowerBound)
                let size = text.distance(from: range.lowerBound, to: range.upperBound)
                let rect = CGRect(x: CGFloat(x) * width, y: CGFloat(y) * height, width: CGFloat(size) * width, height: height)
                context.fill(
                    Path(roundedRect: rect, cornerRadius: 2),
                    with: .color(i == selected ? .orange.opacity(0.65) : .yellow.opacity(0.32))
                )
            }
        }.allowsHitTesting(false)
    }
}
