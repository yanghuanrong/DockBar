import AppKit

/// Touch Bar 音乐组件（④ 布局）：封面 + 「歌名 · 歌手」单行跑马灯，点击切换播放。
/// 进度为「光墙」：光柱被进度头部点亮后驻留，铺满整个键帽背景。
/// 数据来自 NowPlayingStore（mediaremote-adapter），系统任意播放器均可检测。
/// 通道失效或未在播放时显示空闲态，不影响 Dock 其它功能。
final class NowPlayingWidget: NSObject, TouchBarWidget {
    private let store: NowPlayingStore
    private let itemID = NSTouchBarItem.Identifier("com.yanghuanrong.dockbar.widget.nowplaying")

    private let viewport = FixedWidthTouchBarView()
    private let coverView = CoverView()
    private let titleLabel = MarqueeLabel()
    private let tapCatcher = TapCatcher()
    /// 光墙进度背景（A 方案）：进度经过时点亮光柱并驻留辉光
    private let lightWall = LightWallView()
    private var currentTrack: NowPlayingStore.Track?

    private lazy var touchBarItem: NSCustomTouchBarItem = {
        let item = NSCustomTouchBarItem(identifier: itemID)
        item.view = viewport
        return item
    }()

    private enum Metrics {
        static let barHeight: CGFloat = 30
        static let coverSize: CGFloat = 21
    }

    var id: NSTouchBarItem.Identifier { itemID }
    var isEnabled: Bool { Settings.showNowPlaying }
    var contentView: NSView? { viewport }

    init(store: NowPlayingStore = .shared) {
        self.store = store
        super.init()
        configureViews()
    }

    func start() {
        store.onTrackChanged = { [weak self] track in
            self?.update(track: track)
        }
        if isEnabled {
            store.start()
        }
        update(track: store.track)
    }

    func stop() {
        store.stop()
    }

    func reload() {
        // 开关切换时同步 stream 进程生命周期：关掉就停 perl，开着则保活
        if isEnabled {
            store.start()
        } else {
            store.stop()
        }
        applyLayout()
    }

    func applyLayout() {
        rebuild()
    }

    func makeItem() -> NSTouchBarItem {
        rebuild()
        return touchBarItem
    }

    // MARK: - 视图

    private var widgetWidth: CGFloat { CGFloat(Settings.nowPlayingWidgetWidth) }


    // MARK: - 视图

    private func configureViews() {
        // 键帽：深蓝黑底（光墙画布，同额度环的圆角 7 暗色系）
        viewport.wantsLayer = true
        viewport.layer?.cornerRadius = 7
        viewport.layer?.backgroundColor = NSColor(hue: 0.57, saturation: 0.68, brightness: 0.13, alpha: 1).cgColor

        viewport.addSubview(lightWall)

        coverView.frame = NSRect(x: 5, y: (Metrics.barHeight - Metrics.coverSize) / 2, width: Metrics.coverSize, height: Metrics.coverSize)
        viewport.addSubview(coverView)

        // ④ 单行布局：歌名 · 歌手 一行跑马灯，垂直居中；下方彩色粒子进度
        titleLabel.frame = NSRect(x: 31, y: 8, width: 60, height: 14)
        titleLabel.font = NSFont.systemFont(ofSize: 9.5, weight: .medium)
        titleLabel.textColor = .white
        viewport.addSubview(titleLabel)

        // 整体点击切换播放；加在最后 = 最顶层，接管封面/文字区域的触摸
        tapCatcher.onTap = { [weak self] in self?.togglePlayback() }
        tapCatcher.frame = viewport.bounds
        tapCatcher.autoresizingMask = [.width, .height]
        viewport.addSubview(tapCatcher)

        layoutSubviews()
    }

    private func layoutSubviews() {
        let width = widgetWidth
        let height = Metrics.barHeight
        viewport.fixedWidth = width
        viewport.fixedHeight = height
        viewport.frame = NSRect(x: 0, y: 0, width: width, height: height)
        viewport.invalidateIntrinsicContentSize()

        let coverSize = Metrics.coverSize
        coverView.frame = NSRect(x: 5, y: 4, width: coverSize, height: coverSize)

        let textX = coverView.frame.maxX + 5
        let textWidth = max(10, width - textX - 6)
        // ④ 单行文字垂直居中；粒子进度线在其下方
        titleLabel.frame = NSRect(x: textX, y: 8, width: textWidth, height: 14)
        lightWall.frame = NSRect(x: 0, y: 0, width: width, height: height)
    }

    // MARK: - 数据更新

    private func update(track: NowPlayingStore.Track?) {
        currentTrack = track
        rebuild()
    }

    private func rebuild() {
        layoutSubviews()
        guard let track = currentTrack, !track.title.isEmpty else {
            titleLabel.text = "未在播放"
            coverView.artwork = nil
            lightWall.apply(elapsed: 0, duration: 0, rate: 1, timestamp: nil, playing: false)
            setControlsEnabled(false)
            return
        }
        titleLabel.text = track.artist.isEmpty ? track.title : "\(track.title) · \(track.artist)"
        titleLabel.scrollPaused = !track.playing
        coverView.artwork = track.artwork
        lightWall.apply(
            elapsed: track.elapsedTime,
            duration: track.duration,
            rate: track.playbackRate,
            timestamp: track.timestamp,
            playing: track.playing
        )
        setControlsEnabled(true)
    }

    private func setControlsEnabled(_ enabled: Bool) {
        tapCatcher.isEnabled = enabled
    }

    private func togglePlayback() {
        store.sendCommand(named: "TogglePlayPause")
    }
}

    // MARK: - 封面

/// 圆角封面缩略图；无封面时画音符符号。
private final class CoverView: NSView {

    var artwork: NSImage? {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.07).cgColor
        allowedTouchTypes = [.direct]
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if let artwork {
            // 等比缩进填满，避免封面被拉变形
            let ratio = artwork.size.width > 0 ? artwork.size.height / artwork.size.width : 1
            let fit = bounds.insetBy(dx: 0.5, dy: 0.5)
            var drawRect = fit
            if ratio > 1 {
                drawRect.size.width = fit.height / ratio
                drawRect.origin.x += (fit.width - drawRect.width) / 2
            } else if ratio < 1 {
                drawRect.size.height = fit.width * ratio
                drawRect.origin.y += (fit.height - drawRect.height) / 2
            }
            artwork.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1)
        } else {
            guard let image = tintedSymbol(named: "music.note", pointSize: 10, color: .white) else { return }
            image.draw(
                in: bounds.insetBy(dx: 5, dy: 5),
                from: .zero,
                operation: .sourceOver,
                fraction: 0.45,
                respectFlipped: false,
                hints: [.interpolation: NSImageInterpolation.high.rawValue]
            )
        }
    }

}

// MARK: - SF Symbol 染色工具

/// SF Symbols 正确渲染：SymbolConfiguration 定尺寸 + sourceAtop 染色。
/// 直绘模板图是黑色，Touch Bar 黑底上不可见。
func tintedSymbol(named name: String, pointSize: CGFloat, color: NSColor) -> NSImage? {
    guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil),
          let configured = base.withSymbolConfiguration(.init(pointSize: pointSize, weight: .medium))
    else { return nil }
    return NSImage(size: configured.size, flipped: false) { rect in
        configured.draw(in: rect)
        NSGraphicsContext.current?.compositingOperation = .sourceAtop
        color.setFill()
        rect.fill()
        return true
    }
}

// MARK: - 光墙进度背景（A 方案）

/// 深蓝黑键帽上的竖向光柱墙：光柱高度随机、顶端亮底端渐隐；
/// 进度头部经过时点亮光柱并「留下来」驻留辉光（非前进动画），
/// 头部有一道亮束 + 顶端闪烁粒子。播放中缓慢呼吸，暂停时冻结变暗。
private final class LightWallView: NSView {
    private struct Streak {
        var x: CGFloat            // 0..1 相对宽度
        var heightFrac: CGFloat   // 0.3...1.0 随机高度
        var hue: CGFloat          // 青蓝系内偏移
        var brightness: CGFloat
        var phase: CGFloat        // 呼吸相位
        var sparklePhase: CGFloat
        var sparkleHeight: CGFloat // 闪烁粒子所在高度（相对）
    }

    private var elapsed = 0.0
    private var duration = 0.0
    private var rate = 1.0
    private var timestamp: Date?
    private var playing = false
    private var timer: Timer?
    private var timerInterval: TimeInterval = 0
    private var time: CGFloat = 0
    private var streaks: [Streak] = []

    override var isFlipped: Bool { true }

    func apply(elapsed: Double, duration: Double, rate: Double, timestamp: Date?, playing: Bool) {
        self.elapsed = elapsed
        self.duration = duration
        self.rate = rate > 0 ? rate : 1.0
        self.timestamp = timestamp
        self.playing = playing
        syncTimer()
        needsDisplay = true
    }

    private func syncTimer() {
        // 仅在播放中驱动动画（20fps 顺滑省电）；暂停时静态停帧，避免空跑耗电
        let shouldRun = playing && duration > 0 && window != nil
        let targetInterval: TimeInterval = 1.0 / 20
        if shouldRun {
            if timer == nil || abs(timerInterval - targetInterval) > 0.001 {
                timer?.invalidate()
                timerInterval = targetInterval
                timer = Timer.scheduledTimer(withTimeInterval: targetInterval, repeats: true) { [weak self] _ in
                    self?.tick()
                }
                if let timer {
                    RunLoop.main.add(timer, forMode: .common)
                }
            }
        } else if timer != nil {
            timer?.invalidate()
            timer = nil
            timerInterval = 0
        }
    }

    private func tick() {
        time += CGFloat(timerInterval > 0 ? timerInterval : (1.0 / 20))
        needsDisplay = true
    }

    private func ensureStreaks() {
        guard streaks.isEmpty else { return }
        let count = 88
        for _ in 0..<count {
            streaks.append(Streak(
                x: CGFloat.random(in: 0...1),
                heightFrac: CGFloat.random(in: 0.3...1.0),
                hue: CGFloat.random(in: 0...1),
                brightness: CGFloat.random(in: 0.65...1.0),
                phase: CGFloat.random(in: 0...(2 * .pi)),
                sparklePhase: CGFloat.random(in: 0...(2 * .pi)),
                sparkleHeight: CGFloat.random(in: 0.1...0.35)
            ))
        }
        streaks.sort { $0.x < $1.x }
    }

    private var progress: Double {
        guard duration > 0 else { return 0 }
        var t = elapsed
        if playing, let timestamp {
            t += Date().timeIntervalSince(timestamp) * rate
        }
        return min(max(t / duration, 0), 1)
    }

    override func viewDidMoveToWindow() {
        syncTimer()
    }

    override func draw(_ dirtyRect: NSRect) {
        ensureStreaks()
        let p = progress
        let dim = playing ? 1.0 : 0.5

        // 已播放区域：点亮并驻留的光柱；越靠近进度头部越亮（指数渐变过渡）
        for streak in streaks {
            let dist = p - streak.x
            guard dist >= 0 else { continue }
            let nearGlow = CGFloat(exp(-Double(dist) * 7.0))   // 头部 1 → 0.25 距离后衰减到近零
            let justLit = min(max(dist / 0.015, 0), 1)          // 头部刚扫过时快速点亮
            let linger = 0.80 + 0.20 * sin(time * 0.9 + streak.phase)
            let baseAlpha = (0.18 + 0.55 * nearGlow) * (0.65 + 0.35 * justLit) * streak.brightness * linger * dim
            // 颜色：位置彩虹（同当初粒子）+ 时间慢漂移 + 随机微差；靠近头部去饱和变白热
            var hue = streak.x + time * 0.02 + streak.hue * 0.12
            hue = hue.truncatingRemainder(dividingBy: 1)
            if hue < 0 { hue += 1 }
            let sat = 0.55 + (1 - nearGlow) * 0.30
            let top = NSColor(hue: hue, saturation: sat, brightness: 1.0, alpha: min(baseAlpha, 0.95))
            let bottom = NSColor(hue: hue, saturation: min(sat + 0.05, 1), brightness: 0.8, alpha: baseAlpha * 0.08)
            let w = 1.1
            // 靠近头部光柱略长，增强「涌向头部」的层次
            let h = bounds.height * streak.heightFrac * (0.80 + 0.20 * nearGlow)
            let rect = NSRect(x: streak.x * bounds.width - w / 2, y: 0, width: w, height: h)
            NSGradient(colors: [top, bottom])?.draw(in: rect, angle: -90)

            // 顶端闪烁粒子（只有亮柱偶尔闪）
            if streak.brightness > 0.6 {
                let twinkle = max(0, sin(time * 2.6 + streak.sparklePhase)) * 0.95 * justLit * dim
                if twinkle > 0.1 {
                    let size = 1.0
                    NSColor(hue: hue, saturation: 0.45, brightness: 1.0, alpha: twinkle).setFill()
                    NSBezierPath(ovalIn: NSRect(
                        x: streak.x * bounds.width - size / 2,
                        y: h * streak.sparkleHeight - size / 2,
                        width: size,
                        height: size
                    )).fill()
                }
            }
        }

        // 头部：只有一层超柔微光晕 + 临近光柱顶端的星光，不再有独立亮柱
        // 暂停时同样保留，略暗
        if duration > 0 {
            let x = CGFloat(p) * bounds.width
            var headHue = CGFloat(p) + time * 0.02
            headHue = headHue.truncatingRemainder(dividingBy: 1)
            if headHue < 0 { headHue += 1 }
            // 高斯式层叠辉光：4 层由窄到宽逐层减淡，无硬边缘；颜色继承头部彩虹色相
            let bloomPeak: CGFloat = playing ? 1.0 : 0.6
            let layers: [(halfWidth: CGFloat, alpha: CGFloat)] = [
                (1.5, 0.50), (3.5, 0.28), (7, 0.15), (12, 0.06)
            ]
            for layer in layers {
                let rect = NSRect(x: x - layer.halfWidth, y: 0, width: layer.halfWidth * 2, height: bounds.height)
                let path = NSBezierPath(roundedRect: rect, xRadius: layer.halfWidth, yRadius: layer.halfWidth)
                NSGradient(colors: [
                    NSColor(hue: headHue, saturation: 0.22, brightness: 1.0, alpha: layer.alpha * bloomPeak),
                    NSColor(hue: headHue, saturation: 0.40, brightness: 0.9, alpha: layer.alpha * bloomPeak * 0.10)
                ])?.draw(in: path, angle: -90)
            }

            // 头部星光：临近光柱顶端的闪烁粒，与背景星光同语言
            for streak in streaks where abs(p - streak.x) < 0.045 {
                let twinkle = max(0, sin(time * 2.2 + streak.sparklePhase))
                guard twinkle > 0.15 else { continue }
                let glow = CGFloat(exp(-Double(abs(p - streak.x)) * 7.0))
                let size = 0.6 + streak.brightness * 0.5
                NSColor(hue: headHue, saturation: 0.30, brightness: 1.0, alpha: twinkle * (0.45 + 0.5 * glow) * (playing ? 1 : 0.8)).setFill()
                NSBezierPath(ovalIn: NSRect(
                    x: streak.x * bounds.width - size / 2,
                    y: bounds.height * streak.heightFrac * (0.80 + 0.20 * glow) - size / 2,
                    width: size,
                    height: size
                )).fill()
            }
        }
    }
}

// MARK: - 整体点击捕获层

/// 盖满整个组件的透明层：触摸/鼠标抬起即触发播放切换。
private final class TapCatcher: NSView, TouchBarMouseInteractive {
    var onTap: (() -> Void)?
    var isEnabled = true
    private var tracking = false
    private var isMouseHovered = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        allowedTouchTypes = [.direct]
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func touchesBegan(with event: NSEvent) {
        tracking = isEnabled
    }

    override func touchesEnded(with event: NSEvent) {
        defer { tracking = false }
        guard isEnabled, tracking else { return }
        onTap?()
    }

    override func touchesCancelled(with event: NSEvent) {
        tracking = false
    }

    override func mouseDown(with event: NSEvent) {
        tracking = isEnabled
    }

    override func mouseUp(with event: NSEvent) {
        let shouldTap = isEnabled && tracking && bounds.contains(convert(event.locationInWindow, from: nil))
        tracking = false
        guard shouldTap else { return }
        onTap?()
    }

    func setMouseHovered(_ hovered: Bool) {
        guard isMouseHovered != hovered else { return }
        isMouseHovered = hovered
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.borderWidth = hovered ? 1.0 : 0
        layer?.borderColor = hovered ? NSColor.white.withAlphaComponent(0.42).cgColor : nil
    }

    func handleMouseClick() {
        guard isEnabled else { return }
        onTap?()
    }
}

// MARK: - 跑马灯文本

/// 歌名跑马灯：文字超宽时匀速横向循环滚动；不超宽则静止居左。
/// 文本变更时预先光栅化为 CGImage 缓存，滚动帧只做两次位图 blit，彻底避开每帧 CoreText / 中文字体回退开销。
private final class MarqueeLabel: NSView {
    var text: String = "" {
        didSet {
            guard oldValue != text else { return }
            rebuildRenderedText()
        }
    }

    var font: NSFont = .systemFont(ofSize: 9.5, weight: .medium) {
        didSet {
            guard oldValue != font else { return }
            rebuildRenderedText()
        }
    }

    var textColor: NSColor = .white {
        didSet {
            guard oldValue != textColor else { return }
            rebuildRenderedText()
        }
    }

    /// true = 暂停滚动（歌曲暂停时），位置冻结，恢复播放后继续
    var scrollPaused = false {
        didSet {
            guard oldValue != scrollPaused else { return }
            syncTimer()
        }
    }

    /// 两轮滚动之间的空隙
    private let gap: CGFloat = 28
    private var offset: CGFloat = 0
    private var timer: Timer?
    private var cachedImage: CGImage?
    private var cachedTextSize: NSSize = .zero

    private var needsScroll: Bool {
        cachedTextSize.width > bounds.width + 0.5
    }

    private func rebuildRenderedText() {
        offset = 0
        cachedImage = nil
        cachedTextSize = .zero

        if !text.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
            let size = (text as NSString).size(withAttributes: attrs)
            let w = max(1, Int(ceil(size.width * 2)))
            let h = max(1, Int(ceil(size.height * 2)))
            if let ctx = CGContext(
                data: nil,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                ctx.scaleBy(x: 2, y: 2)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                (text as NSString).draw(at: .zero, withAttributes: attrs)
                NSGraphicsContext.restoreGraphicsState()
                cachedImage = ctx.makeImage()
                cachedTextSize = NSSize(width: CGFloat(w) / 2, height: CGFloat(h) / 2)
            }
        }
        needsDisplay = true
        syncTimer()
    }

    private func syncTimer() {
        let shouldRun = needsScroll && window != nil && !text.isEmpty && !scrollPaused
        if shouldRun, timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 15, repeats: true) { [weak self] _ in
                self?.tick()
            }
            if let timer {
                RunLoop.main.add(timer, forMode: .common)
            }
        } else if !shouldRun, timer != nil {
            timer?.invalidate()
            timer = nil
        }
    }

    @objc private func tick() {
        guard !scrollPaused else { return }
        let total = cachedTextSize.width + gap
        guard total > 1 else { return }
        offset += 1.1
        if offset >= total { offset -= total }
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        syncTimer()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let oldWidth = bounds.width
        super.setFrameSize(newSize)
        if abs(oldWidth - newSize.width) > 0.5 {
            offset = 0
            needsDisplay = true
            syncTimer()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let cgImage = cachedImage,
              let ctx = NSGraphicsContext.current?.cgContext,
              cachedTextSize.width > 0
        else { return }

        let y = floor(bounds.midY - cachedTextSize.height / 2)
        if !needsScroll {
            ctx.draw(cgImage, in: CGRect(x: bounds.minX, y: y, width: cachedTextSize.width, height: cachedTextSize.height))
            return
        }

        ctx.saveGState()
        ctx.clip(to: bounds)
        let total = cachedTextSize.width + gap
        ctx.draw(cgImage, in: CGRect(x: bounds.minX - offset, y: y, width: cachedTextSize.width, height: cachedTextSize.height))
        ctx.draw(cgImage, in: CGRect(x: bounds.minX - offset + total, y: y, width: cachedTextSize.width, height: cachedTextSize.height))
        ctx.restoreGState()
    }
}
