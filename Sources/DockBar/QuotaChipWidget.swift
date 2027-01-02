import AppKit

/// Magpie 风格额度板：平台色同心环（5h / 7d / Wk…）+ 平台名，固定窄轨内滑，不挤 Dock。
final class QuotaBoardWidget: NSObject, TouchBarWidget {
    private let store: MagpieQuotaStore
    private let itemID = NSTouchBarItem.Identifier("com.yanghuanrong.dockbar.widget.quotas")
    private var timer: Timer?
    private var entries: [MagpieQuotaEntry] = []

    private let scrollView = NSScrollView()
    private let stackView = NSStackView()
    private let viewport = FixedWidthTouchBarView()
    private lazy var touchBarItem: NSCustomTouchBarItem = {
        let item = NSCustomTouchBarItem(identifier: itemID)
        item.view = viewport
        return item
    }()

    private enum Metrics {
        static let barHeight: CGFloat = 30
        static let spacing: CGFloat = 6
    }

    private var boardWidth: CGFloat { CGFloat(Settings.quotaWidgetWidth) }

    var id: NSTouchBarItem.Identifier { itemID }
    var isEnabled: Bool { Settings.showQuotaWidgets }
    var contentView: NSView? { viewport }

    init(store: MagpieQuotaStore = .shared) {
        self.store = store
        super.init()
        configureViews()
    }

    func start() {
        reload()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.reload()
        }
        if let timer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func reload() {
        applyLayout()
        store.refresh(force: false) { [weak self] entries in
            self?.entries = entries
            self?.rebuildCells()
        }
    }

    func applyLayout() {
        rebuildCells()
    }

    func makeItem() -> NSTouchBarItem {
        rebuildCells()
        return touchBarItem
    }

    private func configureViews() {
        stackView.orientation = .horizontal
        stackView.alignment = .centerY
        stackView.spacing = Metrics.spacing
        stackView.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 6)

        scrollView.documentView = stackView
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.horizontalScrollElasticity = .allowed
        scrollView.verticalScrollElasticity = .none
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.autohidesScrollers = true
        scrollView.autoresizingMask = [.width, .height]

        viewport.wantsLayer = false
        let width = boardWidth
        viewport.fixedWidth = width
        viewport.fixedHeight = Metrics.barHeight
        viewport.frame = NSRect(x: 0, y: 0, width: width, height: Metrics.barHeight)
        scrollView.frame = viewport.bounds.insetBy(dx: 2, dy: 0)
        viewport.addSubview(scrollView)
    }

    private func rebuildCells() {
        stackView.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let providerCounts = Dictionary(grouping: entries, by: \.provider).mapValues(\.count)

        for entry in entries {
            let cell = MagpieQuotaRingCell(
                entry: entry,
                duplicateProvider: (providerCounts[entry.provider] ?? 0) > 1
            )
            cell.onTap = { [weak self] in
                self?.openMagpie()
            }
            stackView.addArrangedSubview(cell)
        }

        stackView.layoutSubtreeIfNeeded()
        let width = boardWidth
        let contentWidth = max(stackView.fittingSize.width + 8, width)
        stackView.setFrameSize(NSSize(width: contentWidth, height: Metrics.barHeight))
        viewport.fixedWidth = width
        viewport.fixedHeight = Metrics.barHeight
        viewport.frame = NSRect(x: 0, y: 0, width: width, height: Metrics.barHeight)
        viewport.invalidateIntrinsicContentSize()
        scrollView.frame = viewport.bounds.insetBy(dx: 2, dy: 0)

        let labels = entries.map { MagpieQuotaRingCell.debugLabel(for: $0) }
        DebugLog.write(
            "quotaBoard chips=\(entries.count) width=\(Int(width)) content=\(Int(contentWidth)) labels=\(labels.joined(separator: "|"))"
        )
    }

    private func openMagpie() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/magpie.app"))
    }
}

// MARK: - Magpie-style ring cell

/// 同心进度环 + 平台缩写 + 窗口标签（5h/7d/Wk），对齐 Magpie 卡片信息密度。
private final class MagpieQuotaRingCell: NSView, TouchBarMouseInteractive {
    var onTap: (() -> Void)?

    private let entry: MagpieQuotaEntry
    private let duplicateProvider: Bool
    private var tracking = false
    private var isMouseHovered = false

    private enum Layout {
        static let minWidth: CGFloat = 70
        static let height: CGFloat = 28
        static let ringSize: CGFloat = 22
        static let textPad: CGFloat = 6
    }

    private let cellWidth: CGFloat

    init(entry: MagpieQuotaEntry, duplicateProvider: Bool) {
        self.entry = entry
        self.duplicateProvider = duplicateProvider
        let label = Self.platformLabel(entry: entry, duplicate: duplicateProvider)
        let labelWidth = (label as NSString).size(
            withAttributes: [.font: NSFont.systemFont(ofSize: 8.5, weight: .bold)]
        ).width
        let legend = Self.legendPreview(for: entry)
        let legendWidth = (legend as NSString).size(
            withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 6.5, weight: .medium)]
        ).width
        let textWidth = max(labelWidth, legendWidth)
        self.cellWidth = max(Layout.minWidth, ceil(Layout.ringSize + 3 + textWidth + Layout.textPad))
        super.init(frame: NSRect(x: 0, y: 0, width: cellWidth, height: Layout.height))
        wantsLayer = true
        layer?.cornerRadius = 7
        // 键帽质感（D）：深灰底 + 顶部一丝玻璃高光，无边框；平台色只做环/文字点缀
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
        layer?.borderWidth = 0
        allowedTouchTypes = [.direct]
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: cellWidth),
            heightAnchor.constraint(equalToConstant: Layout.height)
        ])

        let tipWindows = entry.windows.map {
            "\($0.name) 已使用 \(Int($0.used.rounded()))%"
        }.joined(separator: " · ")
        let balance = entry.balanceText.map { "余额 \($0)" }
        toolTip = [entry.displayName, entry.plan, entry.user, tipWindows, balance]
            .compactMap { $0?.nilIfEmpty }
            .joined(separator: "\n")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    static func debugLabel(for entry: MagpieQuotaEntry) -> String {
        let platform = platformLabel(entry: entry, duplicate: true)
        let wins = entry.windows.prefix(3).map { "\($0.shortLabel)\(Int($0.used.rounded()))%" }.joined(separator: "/")
        if wins.isEmpty, let bal = entry.balanceText {
            return "\(platform):\(bal)"
        }
        return "\(platform):\(wins)"
    }

    private static func legendPreview(for entry: MagpieQuotaEntry) -> String {
        if entry.windows.isEmpty {
            return entry.balanceText?.replacingOccurrences(of: " ", with: "") ?? "—"
        }
        // 与 Magpie 统一：展示已使用 %
        return entry.windows.prefix(2).map {
            "\($0.shortLabel)\(Int($0.used.rounded()))%"
        }.joined(separator: " ")
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let accent = Self.accentColor(for: entry.provider)
        let ringBox = NSRect(x: 3, y: (bounds.height - Layout.ringSize) / 2, width: Layout.ringSize, height: Layout.ringSize)
        drawRings(in: ringBox, accent: accent)

        let platform = Self.platformLabel(entry: entry, duplicate: duplicateProvider)
        let platformAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 8.5, weight: .bold),
            .foregroundColor: accent
        ]
        let platformSize = (platform as NSString).size(withAttributes: platformAttrs)
        let textX = ringBox.maxX + 3
        let platformOrigin = NSPoint(x: textX, y: bounds.midY + 1)
        (platform as NSString).draw(at: platformOrigin, withAttributes: platformAttrs)

        let legend = legendText()
        let legendAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 6.5, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.72)
        ]
        let legendOrigin = NSPoint(
            x: textX,
            y: bounds.midY - platformSize.height
        )
        (legend as NSString).draw(at: legendOrigin, withAttributes: legendAttrs)
    }

    private func legendText() -> String {
        Self.legendPreview(for: entry)
    }

    private func drawRings(in box: NSRect, accent: NSColor) {
        let center = NSPoint(x: box.midX, y: box.midY)
        let windows = Array(entry.windows.prefix(3))

        if windows.isEmpty {
            // 余额型：单环 + 中心点
            drawTrack(center: center, radius: 8.5, lineWidth: 2.2)
            let bal = entry.balanceText ?? ""
            let empty = bal.contains("0.00") || bal.contains("¥0") || bal == "$0"
            let color = empty ? NSColor.systemOrange : accent
            drawArc(center: center, radius: 8.5, lineWidth: 2.2, progress: empty ? 0.08 : 0.72, color: color)
            return
        }

        // 外→内：5h / 7d / Wk，贴合 Magpie 多窗口环
        let configs: [(radius: CGFloat, width: CGFloat)] = [
            (9.0, 2.3),
            (6.4, 2.1),
            (3.9, 1.9)
        ]
        for (index, window) in windows.enumerated() {
            let cfg = configs[index]
            drawTrack(center: center, radius: cfg.radius, lineWidth: cfg.width)
            let progress = max(0, min(1, window.used / 100))
            let color = ringColor(index: index, accent: accent, used: window.used)
            drawArc(
                center: center,
                radius: cfg.radius,
                lineWidth: cfg.width,
                progress: progress,
                color: color
            )
        }
    }

    private func drawTrack(center: NSPoint, radius: CGFloat, lineWidth: CGFloat) {
        let path = NSBezierPath()
        path.appendArc(
            withCenter: center,
            radius: radius,
            startAngle: 0,
            endAngle: 360
        )
        NSColor.white.withAlphaComponent(0.12).setStroke()
        path.lineWidth = lineWidth
        path.lineCapStyle = .round
        path.stroke()
    }

    private func drawArc(
        center: NSPoint,
        radius: CGFloat,
        lineWidth: CGFloat,
        progress: CGFloat,
        color: NSColor
    ) {
        guard progress > 0.001 else { return }
        let path = NSBezierPath()
        // 从 12 点钟方向顺时针（AppKit 角度逆时针，故用负向）
        let start: CGFloat = 90
        let end = start - 360 * progress
        path.appendArc(
            withCenter: center,
            radius: radius,
            startAngle: start,
            endAngle: end,
            clockwise: true
        )
        color.setStroke()
        path.lineWidth = lineWidth
        path.lineCapStyle = .round
        path.stroke()
    }

    private func ringColor(index: Int, accent: NSColor, used: Double) -> NSColor {
        // 已使用越高越告警
        if used >= 80 { return NSColor.systemRed.withAlphaComponent(0.95) }
        if used >= 60 { return NSColor.systemOrange.withAlphaComponent(0.95) }
        switch index {
        case 0: return accent
        case 1: return accent.withAlphaComponent(0.75)
        default: return accent.withAlphaComponent(0.55)
        }
    }

    private static func platformLabel(entry: MagpieQuotaEntry, duplicate: Bool) -> String {
        let base = shortPlatform(entry.provider)
        guard duplicate else { return base }
        if let plan = shortPlan(entry.plan) {
            return "\(base) \(plan)"
        }
        if entry.balanceText != nil {
            return "\(base) 余额"
        }
        if !entry.user.isEmpty {
            let local = entry.user.split(separator: "@").first.map(String.init) ?? entry.user
            return "\(base) \(String(local.prefix(4)))"
        }
        return base
    }

    /// 可读计划名，避免 Cur·P / Cur·F 这种单字母。
    private static func shortPlan(_ plan: String) -> String? {
        let p = plan.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty else { return nil }
        switch p.lowercased() {
        case "premium", "pro", "plus": return "Pro"
        case "free", "hobby": return "Free"
        case "max", "ultra": return "Max"
        case "coding plan", "coding": return "Plan"
        default:
            if p.count <= 5 { return p }
            return String(p.prefix(4))
        }
    }

    private static func shortPlatform(_ provider: String) -> String {
        switch provider.lowercased() {
        case "cursor": return "Cursor"
        case "deepseek": return "DeepSeek"
        case let p where p.hasPrefix("volcengine"): return "火山"
        case "zai": return "Z.ai"
        case "antigravity", "agy": return "Agy"
        case "gemini", "google": return "Gemini"
        case "codex", "openai", "chatgpt": return "GPT"
        case "claude", "anthropic": return "Claude"
        case "copilot": return "Copilot"
        default: return String(provider.prefix(6))
        }
    }

    private static func accentColor(for provider: String) -> NSColor {
        switch provider.lowercased() {
        case "cursor":
            return NSColor(calibratedRed: 0.42, green: 0.62, blue: 1.0, alpha: 1)
        case "deepseek":
            return NSColor(calibratedRed: 0.30, green: 0.45, blue: 0.98, alpha: 1)
        case let p where p.hasPrefix("volcengine"):
            return NSColor(calibratedRed: 0.10, green: 0.78, blue: 0.70, alpha: 1)
        case "zai":
            return NSColor(calibratedRed: 0.55, green: 0.36, blue: 0.96, alpha: 1)
        case "antigravity", "agy":
            return NSColor(calibratedRed: 0.98, green: 0.55, blue: 0.22, alpha: 1)
        case "gemini", "google":
            return NSColor(calibratedRed: 0.35, green: 0.72, blue: 0.98, alpha: 1)
        case "codex", "openai", "chatgpt":
            return NSColor(calibratedRed: 0.45, green: 0.85, blue: 0.55, alpha: 1)
        case "claude", "anthropic":
            return NSColor(calibratedRed: 0.85, green: 0.55, blue: 0.35, alpha: 1)
        default:
            return NSColor.white.withAlphaComponent(0.7)
        }
    }

    private func setPressed(_ pressed: Bool) {
        let alpha: CGFloat = pressed ? 0.24 : (isMouseHovered ? 0.20 : 0.12)
        layer?.backgroundColor = NSColor.white.withAlphaComponent(alpha).cgColor
        layer?.borderWidth = isMouseHovered ? 0.75 : 0
        layer?.borderColor = isMouseHovered ? NSColor.white.withAlphaComponent(0.35).cgColor : nil
    }

    func setMouseHovered(_ hovered: Bool) {
        guard isMouseHovered != hovered else { return }
        isMouseHovered = hovered
        setPressed(tracking)
    }

    func handleMouseClick() {
        onTap?()
    }

    override func mouseDown(with event: NSEvent) {
        tracking = true
        setPressed(true)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            tracking = false
            setPressed(false)
        }
        guard tracking, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onTap?()
    }

    override func touchesBegan(with event: NSEvent) {
        tracking = true
        setPressed(true)
    }

    override func touchesEnded(with event: NSEvent) {
        defer {
            tracking = false
            setPressed(false)
        }
        guard tracking else { return }
        onTap?()
    }

    override func touchesCancelled(with event: NSEvent) {
        tracking = false
        setPressed(false)
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
