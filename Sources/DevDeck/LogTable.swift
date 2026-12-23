import AppKit
import DevDeckCore
import SwiftUI

/// 수만 줄을 가볍게 그리려고 SwiftUI List 대신 NSTableView를 쓴다.
struct LogTable: NSViewRepresentable {
    let session: LogSession

    func makeCoordinator() -> Coordinator { Coordinator(session) }

    func makeNSView(context: Context) -> NSScrollView {
        let c = context.coordinator
        let table = CopyTable()
        table.headerView = NSTableHeaderView()
        table.usesAlternatingRowBackgroundColors = false
        table.rowHeight = 17
        table.intercellSpacing = NSSize(width: 6, height: 0)
        table.allowsMultipleSelection = true
        table.style = .plain
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        for (id, title, w) in [("time", "시간", 135.0), ("level", "", 18), ("tag", "태그", 150), ("message", "내용", 900)] {
            let col = NSTableColumn(identifier: .init(id))
            col.title = title
            col.width = w
            col.minWidth = id == "level" ? 18 : 50
            table.addTableColumn(col)
        }
        table.dataSource = c
        table.delegate = c
        table.onCopy = { [weak c] in c?.copyRows() }
        let menu = NSMenu()
        menu.addItem(withTitle: "복사", action: #selector(Coordinator.copyRows), keyEquivalent: "").target = c
        menu.addItem(withTitle: "내용만 복사", action: #selector(Coordinator.copyMessages), keyEquivalent: "").target = c
        table.menu = menu
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        c.table = table
        c.observe(scroll)
        c.attach()
        return scroll
    }

    func updateNSView(_ v: NSScrollView, context: Context) {
        if session.follow { context.coordinator.scrollToEnd() }
    }

    static func dismantleNSView(_ v: NSScrollView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
        coordinator.session.onChange = nil
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let session: LogSession
        weak var table: NSTableView?
        private let font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)

        init(_ s: LogSession) { session = s }

        func attach() {
            session.onChange = { [weak self] dropped, reload in self?.changed(dropped, reload) }
            table?.reloadData()
        }

        func observe(_ scroll: NSScrollView) {
            // 사용자가 직접 스크롤했을 때만 따라가기를 켜고 끈다.
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)),
                                                   name: NSScrollView.didLiveScrollNotification, object: scroll)
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)),
                                                   name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        }

        @objc private func scrolled(_ n: Notification) {
            guard let scroll = n.object as? NSScrollView, let doc = scroll.documentView else { return }
            let atEnd = scroll.contentView.bounds.maxY >= doc.frame.height - 30
            if session.follow != atEnd { session.follow = atEnd }
        }

        private func changed(_ dropped: Int, _ reload: Bool) {
            guard let table, let clip = table.enclosingScrollView?.contentView else { return }
            if reload {
                table.reloadData()
            } else if dropped > 0 {
                // 앞줄이 잘려도 보던 위치와 선택이 그대로 있게 한다.
                let y = clip.bounds.origin.y
                let rows = IndexSet(table.selectedRowIndexes.compactMap { $0 >= dropped ? $0 - dropped : nil })
                table.reloadData()
                table.selectRowIndexes(rows, byExtendingSelection: false)
                if !session.follow {
                    clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: max(0, y - CGFloat(dropped) * table.rowHeight)))
                }
            } else {
                table.noteNumberOfRowsChanged()
            }
            if session.follow { scrollToEnd() }
        }

        func scrollToEnd() {
            guard let table, table.numberOfRows > 0, let clip = table.enclosingScrollView?.contentView else { return }
            let x = clip.bounds.origin.x
            table.scrollRowToVisible(table.numberOfRows - 1)
            if clip.bounds.origin.x != x { clip.scroll(to: NSPoint(x: x, y: clip.bounds.origin.y)) }
        }

        func numberOfRows(in t: NSTableView) -> Int { session.shown.count }

        func tableView(_ t: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
            guard let col, session.shown.indices.contains(row) else { return nil }
            let e = session.shown[row]
            let field = t.makeView(withIdentifier: col.identifier, owner: nil) as? NSTextField ?? {
                let f = NSTextField(labelWithString: "")
                f.identifier = col.identifier
                f.font = font
                f.lineBreakMode = .byTruncatingTail
                f.cell?.usesSingleLineMode = true
                return f
            }()
            field.textColor = Self.color(e.level)
            switch col.identifier.rawValue {
            case "time": field.stringValue = e.time; field.textColor = .secondaryLabelColor
            case "level": field.stringValue = e.level.letter
            case "tag": field.stringValue = e.tag; field.textColor = .secondaryLabelColor
            default: field.stringValue = String(e.message.prefix(2000))
            }
            return field
        }

        func tableViewSelectionDidChange(_ n: Notification) {
            guard let table, session.shown.indices.contains(table.selectedRow) else { return }
            session.selected = session.shown[table.selectedRow]
            session.follow = false
        }

        private var picked: [LogEntry] {
            guard let table else { return [] }
            var rows = table.selectedRowIndexes
            if table.clickedRow >= 0, !rows.contains(table.clickedRow) { rows = [table.clickedRow] }
            return rows.compactMap { session.shown.indices.contains($0) ? session.shown[$0] : nil }
        }
        @objc func copyRows() { Clipboard.copy(picked.map(\.line).joined(separator: "\n")) }
        @objc func copyMessages() { Clipboard.copy(picked.map(\.message).joined(separator: "\n")) }

        static func color(_ l: LogLevel) -> NSColor {
            switch l {
            case .verbose: return .secondaryLabelColor
            case .debug: return .labelColor
            case .info: return .systemGreen
            case .warn: return .systemOrange
            case .error, .fatal: return .systemRed
            }
        }
    }
}

final class CopyTable: NSTableView {
    var onCopy: (() -> Void)?
    @objc func copy(_ sender: Any?) { onCopy?() }
}

enum Clipboard {
    static func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
    static func copy(png: Data) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(png, forType: .png)
    }
    static func copy(file: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([file as NSURL])
    }
}
