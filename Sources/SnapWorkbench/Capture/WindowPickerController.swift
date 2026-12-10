import AppKit
import ScreenCaptureKit

@MainActor
final class WindowPickerController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let windows: [SCWindow]
    private let onSelect: (SCWindow) -> Void
    private let table = NSTableView()
    init(windows: [SCWindow], onSelect: @escaping (SCWindow) -> Void) {
        self.windows = windows; self.onSelect = onSelect
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 420), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "选择要截取的窗口"; window.center(); window.isReleasedWhenClosed = false
        let root = NSView(); window.contentView = root
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("window")); column.title = "应用与窗口"; column.width = 570; table.addTableColumn(column)
        table.delegate = self; table.dataSource = self; table.rowHeight = 34; table.target = self; table.doubleAction = #selector(captureSelected)
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true
        let capture = NSButton(title: "截取所选窗口", target: self, action: #selector(captureSelected)); capture.keyEquivalent = "\r"
        [scroll, capture].forEach { root.addSubview($0); $0.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([scroll.topAnchor.constraint(equalTo: root.topAnchor, constant: 12), scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12), scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12), scroll.bottomAnchor.constraint(equalTo: capture.topAnchor, constant: -12), capture.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16), capture.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12)])
        if !windows.isEmpty { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
    }
    required init?(coder: NSCoder) { nil }
    func numberOfRows(in tableView: NSTableView) -> Int { windows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = windows[row]
        return NSTextField(labelWithString: "\(item.owningApplication?.applicationName ?? "应用") — \(item.title?.isEmpty == false ? item.title! : "未命名窗口")")
    }
    @objc private func captureSelected() { guard windows.indices.contains(table.selectedRow) else { return }; let selected = windows[table.selectedRow]; close(); onSelect(selected) }
}
