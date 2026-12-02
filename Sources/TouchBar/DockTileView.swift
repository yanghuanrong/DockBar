import AppKit

/// Pock 同款：作为 NSScrubberItemView，才能稳定收到 Touch Bar 触摸选中。
final class DockTileView: NSScrubberItemView {
    private let contentView = NSView()
    private let frontmostView = NSView()
    private let iconView = NSImageView()
    private let dotView = NSView()

    private var didSetup = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupIfNeeded()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupIfNeeded()
    }

    private func setupIfNeeded() {
        guard !didSetup else { return }
        didSetup = true

        wantsLayer = true
        contentView.wantsLayer = true
        frontmostView.wantsLayer = true
        iconView.wantsLayer = true
        dotView.wantsLayer = true

        addSubview(contentView)
        contentView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            contentView.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentView.topAnchor.constraint(equalTo: topAnchor),
            contentView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        frontmostView.layer?.masksToBounds = true
        frontmostView.layer?.cornerRadius = 6
        contentView.addSubview(frontmostView)
        frontmostView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            frontmostView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            frontmostView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            frontmostView.topAnchor.constraint(equalTo: contentView.topAnchor),
            frontmostView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        ])

        iconView.imageScaling = .scaleProportionallyDown
        contentView.addSubview(iconView)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),
            iconView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 1),
            iconView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor)
        ])

        dotView.layer?.cornerRadius = 1.5
        dotView.layer?.backgroundColor = NSColor.lightGray.cgColor
        contentView.addSubview(dotView)
        dotView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dotView.widthAnchor.constraint(equalToConstant: 3),
            dotView.heightAnchor.constraint(equalToConstant: 3),
            dotView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            dotView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor)
        ])
    }

    func configure(tile: DockTile, iconSize: CGFloat = 24) {
        setupIfNeeded()

        if tile.kind == .divider {
            iconView.image = nil
            iconView.alphaValue = 0
            dotView.layer?.opacity = 0
            frontmostView.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.22).cgColor
            frontmostView.layer?.cornerRadius = 0.5
            return
        }

        frontmostView.layer?.cornerRadius = 6

        if let url = tile.url, let image = IconCache.image(for: url, pointSize: iconSize) {
            iconView.image = image
            iconView.alphaValue = (tile.isRunning || tile.kind == .trash) ? 1 : 0.42
        } else {
            iconView.image = nil
            iconView.alphaValue = 0.42
        }

        // 对齐 Pock：前台用 darkGray 底托
        frontmostView.layer?.backgroundColor = tile.isFrontmost
            ? NSColor.darkGray.cgColor
            : NSColor.clear.cgColor

        switch tile.kind {
        case .app where tile.isRunning || tile.isFrontmost:
            dotView.layer?.opacity = 1
            dotView.layer?.backgroundColor = tile.isFrontmost
                ? NSColor.white.cgColor
                : NSColor.lightGray.cgColor
        default:
            dotView.layer?.opacity = 0
        }
    }
}
