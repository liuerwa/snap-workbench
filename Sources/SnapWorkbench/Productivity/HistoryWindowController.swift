import AppKit

@MainActor
final class HistoryWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let store: HistoryStore
    private let onOpen: (NSImage) -> Void
    private let tableView = NSTableView()
    private let preview = NSImageView()
    private let previewLabel = NSTextField(labelWithString: "请选择一张历史图片")
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let enabledButton = NSButton(checkboxWithTitle: "保存截图历史", target: nil, action: nil)
    private let deleteButton = NSButton(title: "删除所选", target: nil, action: nil)
    private let clearButton = NSButton(title: "清空历史…", target: nil, action: nil)
    private let openButton = NSButton(title: "打开编辑器", target: nil, action: nil)
    private var observers: [NSObjectProtocol] = []
    private var displayedEntries: [HistoryEntry] = []
    private var selectedID: String?
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateStyle = .medium
        formatter.timeStyle = .medium
        return formatter
    }()

    convenience init(onOpen: @escaping (NSImage) -> Void) {
        self.init(store: .shared, onOpen: onOpen)
    }

    init(store: HistoryStore, onOpen: @escaping (NSImage) -> Void) {
        self.store = store
        self.onOpen = onOpen
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 570),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "截图历史"
        window.minSize = NSSize(width: 700, height: 420)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        buildContent(in: window)
        startObserving()
        render()
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("不支持从归档创建历史窗口") }

    deinit { for observer in observers { NotificationCenter.default.removeObserver(observer) } }

    override func showWindow(_ sender: Any?) {
        startObserving()
        store.refresh()
        super.showWindow(sender)
    }

    private func startObserving() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: HistoryStore.didChangeNotification, object: store, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.render() }
        })
        observers.append(center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.render() }
        })
    }

    private func buildContent(in window: NSWindow) {
        let content = NSView()
        window.contentView = content
        enabledButton.target = self
        enabledButton.action = #selector(toggleEnabled)
        enabledButton.toolTip = "默认关闭。关闭后停止记录，已有图片可继续查看或删除。"
        deleteButton.target = self
        deleteButton.action = #selector(deleteSelected)
        clearButton.target = self
        clearButton.action = #selector(clearHistory)
        openButton.target = self
        openButton.action = #selector(openSelected)
        openButton.keyEquivalent = "\r"
        let footer = NSStackView(views: [deleteButton, clearButton, NSView(), openButton])
        footer.spacing = 10
        footer.orientation = .horizontal

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("history"))
        column.title = "历史图片"
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 64
        tableView.style = .sourceList
        tableView.allowsMultipleSelection = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(openSelected)
        let list = NSScrollView()
        list.documentView = tableView
        list.hasVerticalScroller = true
        list.borderType = .bezelBorder

        preview.imageScaling = .scaleProportionallyUpOrDown
        preview.imageAlignment = .alignCenter
        preview.setContentHuggingPriority(.defaultLow, for: .horizontal)
        preview.setContentHuggingPriority(.defaultLow, for: .vertical)
        preview.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        preview.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        previewLabel.alignment = .center
        previewLabel.textColor = .secondaryLabelColor
        previewLabel.lineBreakMode = .byTruncatingMiddle
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        let previewContainer = NSView()
        for view in [preview, previewLabel] { view.translatesAutoresizingMaskIntoConstraints = false; previewContainer.addSubview(view) }
        NSLayoutConstraint.activate([
            preview.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 12),
            preview.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -12),
            preview.topAnchor.constraint(equalTo: previewContainer.topAnchor, constant: 8),
            preview.bottomAnchor.constraint(equalTo: previewLabel.topAnchor, constant: -8),
            previewLabel.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 8),
            previewLabel.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -8),
            previewLabel.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor, constant: -10)
        ])
        for view in [enabledButton, statusLabel, list, previewContainer, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            enabledButton.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            enabledButton.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            statusLabel.leadingAnchor.constraint(equalTo: enabledButton.leadingAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            statusLabel.topAnchor.constraint(equalTo: enabledButton.bottomAnchor, constant: 8),
            list.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            list.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 12),
            list.widthAnchor.constraint(equalToConstant: 280),
            list.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -12),
            previewContainer.leadingAnchor.constraint(equalTo: list.trailingAnchor, constant: 12),
            previewContainer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            previewContainer.topAnchor.constraint(equalTo: list.topAnchor),
            previewContainer.bottomAnchor.constraint(equalTo: list.bottomAnchor),
            footer.leadingAnchor.constraint(equalTo: list.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14)
        ])
    }

    private func render() {
        let preferredID = selectedID
        displayedEntries = store.entries
        enabledButton.state = store.isEnabled ? .on : .off
        let policy = store.isEnabled ? "已开启，最多保留 \(store.maximumCount) 张。" : "已关闭，不记录新截图；已有记录仍可查看或删除。"
        statusLabel.stringValue = store.lastError ?? "\(policy) 当前 \(displayedEntries.count) 张。"
        statusLabel.toolTip = store.directoryURL.path
        tableView.reloadData()
        let row = preferredID.flatMap { id in displayedEntries.firstIndex(where: { $0.id == id }) }
        if let row {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else if !displayedEntries.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        } else {
            tableView.deselectAll(nil)
        }
        clearButton.isEnabled = !displayedEntries.isEmpty
        updateSelection()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { displayedEntries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard displayedEntries.indices.contains(row) else { return nil }
        let entry = displayedEntries[row]
        let identifier = NSUserInterfaceItemIdentifier("historyCell")
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = identifier
            let image = NSImageView()
            image.imageScaling = .scaleProportionallyUpOrDown
            let label = NSTextField(labelWithString: "")
            label.font = .systemFont(ofSize: 12)
            label.lineBreakMode = .byTruncatingTail
            for view in [image, label] { view.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(view) }
            cell.imageView = image
            cell.textField = label
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 64),
                image.heightAnchor.constraint(equalToConstant: 48),
                label.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 10),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        }
        cell.textField?.stringValue = Self.dateFormatter.string(from: entry.createdAt)
        cell.imageView?.image = NSImage(contentsOf: entry.fileURL)
        cell.toolTip = "双击打开编辑器"
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateSelection() }

    private var selectedEntry: HistoryEntry? {
        let row = tableView.selectedRow
        return displayedEntries.indices.contains(row) ? displayedEntries[row] : nil
    }

    private func updateSelection() {
        let entry = selectedEntry
        selectedID = entry?.id
        deleteButton.isEnabled = entry != nil
        openButton.isEnabled = false
        preview.image = nil
        guard let entry else {
            previewLabel.stringValue = displayedEntries.isEmpty ? "暂无历史图片" : "请选择一张历史图片"
            return
        }
        do {
            let image = try store.image(for: entry)
            preview.image = image
            if let cgImage = image.bitmapCGImage {
                previewLabel.stringValue = "\(Self.dateFormatter.string(from: entry.createdAt)) · \(cgImage.width) × \(cgImage.height) 像素"
            }
            openButton.isEnabled = true
        } catch {
            previewLabel.stringValue = error.localizedDescription
        }
    }

    @objc private func toggleEnabled() { store.isEnabled = enabledButton.state == .on; render() }

    @objc private func openSelected() {
        guard let entry = selectedEntry else { return }
        do { onOpen(try store.image(for: entry)) }
        catch { ProductivityWindowSupport.showError(error.localizedDescription, for: window) }
    }

    @objc private func deleteSelected() {
        guard let entry = selectedEntry else { return }
        do { try store.delete(entry); render() }
        catch { ProductivityWindowSupport.showError(error.localizedDescription, for: window) }
    }

    @objc private func clearHistory() {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "清空全部截图历史？"
        alert.informativeText = "这将删除本地保存的 \(store.entries.count) 张历史图片，无法撤销。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "清空历史")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn, let self else { return }
            do { try self.store.clear(); self.render() }
            catch { ProductivityWindowSupport.showError(error.localizedDescription, for: window) }
        }
    }

    func windowWillClose(_ notification: Notification) {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }
}
