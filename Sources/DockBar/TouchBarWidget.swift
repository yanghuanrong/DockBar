import AppKit

/// 通用 Touch Bar 小部件协议（Magpie / Agy / 后续其它都实现它）。
protocol TouchBarWidget: AnyObject {
    var id: NSTouchBarItem.Identifier { get }
    var isEnabled: Bool { get }
    func start()
    func stop()
    func reload()
    /// 仅按 Settings 重排宽度；默认等同 reload。
    func applyLayout()
    func makeItem() -> NSTouchBarItem
}

extension TouchBarWidget {
    func applyLayout() { reload() }
}

/// 组装已启用小部件，供 Dock 条左侧插入。
final class WidgetHost {
    private(set) var widgets: [TouchBarWidget]
    var onStripNeedsUpdate: (() -> Void)?

    init(widgets: [TouchBarWidget]) {
        self.widgets = widgets
    }

    func start() {
        widgets.forEach { $0.start() }
    }

    func stop() {
        widgets.forEach { $0.stop() }
    }

    func reloadSettings() {
        widgets.forEach { $0.reload() }
        onStripNeedsUpdate?()
    }

    /// 只同步布局宽度，不触发额度网络刷新（拖动分隔条时用）。
    func applyLayout() {
        widgets.forEach { $0.applyLayout() }
    }

    /// Dock 模式下左侧小部件 identifiers（按注册顺序）。
    func leadingIdentifiers() -> [NSTouchBarItem.Identifier] {
        widgets.filter(\.isEnabled).map(\.id)
    }

    func makeItem(for identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        widgets.first(where: { $0.id == identifier })?.makeItem()
    }

    func debugSnapshot() -> String {
        widgets.map { w in
            "\(w.id.rawValue):enabled=\(w.isEnabled)"
        }.joined(separator: ",")
    }
}

/// 向 NSTouchBar 报告固定 intrinsic 宽度，避免 item 被拉满。
/// 系统 remount 后常把 frame 清成 0，这里拒绝零尺寸并在 layout 时回调同步子视图。
final class FixedWidthTouchBarView: NSView {
    var fixedWidth: CGFloat = 200
    var fixedHeight: CGFloat = 30
    var onLayout: (() -> Void)?

    override var intrinsicContentSize: NSSize {
        NSSize(width: fixedWidth, height: fixedHeight)
    }

    override var frame: NSRect {
        get { super.frame }
        set {
            var next = newValue
            if next.width <= 1 { next.size.width = fixedWidth }
            if next.height <= 1 { next.size.height = fixedHeight }
            super.frame = next
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let width = newSize.width > 1 ? newSize.width : fixedWidth
        let height = newSize.height > 1 ? newSize.height : fixedHeight
        super.setFrameSize(NSSize(width: width, height: height))
    }

    override func layout() {
        if bounds.width <= 1 || bounds.height <= 1 {
            super.setFrameSize(NSSize(width: fixedWidth, height: fixedHeight))
        }
        super.layout()
        onLayout?()
    }
}
