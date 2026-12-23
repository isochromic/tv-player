#if os(iOS)
import SwiftUI
import UIKit

/// One line of an arrow menu.
struct ArrowMenuItem {
    let title: String
    let symbol: String
    let action: () -> Void
}

/// A group of lines, with an optional small heading.
struct ArrowMenuSection {
    var title = ""
    let items: [ArrowMenuItem]
}

/// Lets something outside the round button (the word "Home") open its menu.
@MainActor
final class ArrowMenuOpener {
    fileprivate weak var button: UIButton?

    func open() { button?.performPrimaryAction() }
}

/// A small round glass arrow whose menu grows out of the circle and shrinks back into it.
///
/// UIKit, because a SwiftUI `Menu` animates its whole label and can't be opened from outside: with "Home" in the
/// label the word flew off with the arrow, and with only the arrow in it a tap on "Home" couldn't open the menu.
struct ArrowMenuButton: UIViewRepresentable {
    /// The circle is drawn at `diameter`; the view (and the tap area) is `tapSize`.
    static let diameter: CGFloat = 32
    static let tapSize: CGFloat = 44

    let sections: [ArrowMenuSection]
    let tint: Color
    let label: String
    /// How far left of this view the open menu starts, so it lines up with the word in front of the arrow.
    var menuInset: CGFloat = 0
    let opener: ArrowMenuOpener

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ArrowMenuHost {
        let host = ArrowMenuHost()
        host.button.accessibilityLabel = label
        opener.button = host.button
        return host
    }

    func updateUIView(_ host: ArrowMenuHost, context: Context) {
        opener.button = host.button
        host.button.menuInset = menuInset + (Self.tapSize - Self.diameter) / 2
        context.coordinator.update(host.button, sections: sections, tint: tint)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ArrowMenuHost, context: Context) -> CGSize? {
        CGSize(width: Self.tapSize, height: Self.tapSize)
    }

    @MainActor
    final class Coordinator {
        private var sections: [ArrowMenuSection] = []
        private var shown: [String]?
        private var shownTint: Color?

        /// Home redraws often (scores): the menu is replaced only when its lines change, so an open one stays put.
        func update(_ button: UIButton, sections: [ArrowMenuSection], tint: Color) {
            self.sections = sections
            let lines = sections.flatMap { [$0.title] + $0.items.flatMap { [$0.title, $0.symbol] } }
            guard lines != shown || tint != shownTint else { return }
            shown = lines
            shownTint = tint
            let iconColor = UIColor(tint)
            button.menu = UIMenu(children: sections.enumerated().map { s, section in
                UIMenu(title: section.title, options: .displayInline, children: section.items.enumerated().map { i, item in
                    let image = UIImage(systemName: item.symbol)?.withTintColor(iconColor, renderingMode: .alwaysOriginal)
                    return UIAction(title: item.title, image: image) { [weak self] _ in self?.run(s, i) }
                })
            })
        }

        /// Looks the action up when tapped, so it is always the newest one.
        private func run(_ section: Int, _ item: Int) {
            guard sections.indices.contains(section), sections[section].items.indices.contains(item) else { return }
            sections[section].items[item].action()
        }
    }
}

/// Holds the round button in the middle of its larger tap area.
final class ArrowMenuHost: UIView {
    let button = WideTapButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        var config = UIButton.Configuration.glass()
        config.cornerStyle = .capsule
        config.contentInsets = .zero
        config.baseForegroundColor = .white
        config.image = UIImage(systemName: "chevron.down",
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .bold))
        button.configuration = config
        button.showsMenuAsPrimaryAction = true
        button.preferredMenuElementOrder = .fixed
        addSubview(button)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let d = ArrowMenuButton.diameter
        button.bounds = CGRect(x: 0, y: 0, width: d, height: d)
        button.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }
}

/// Takes taps a little outside its circle, up to `tapSize`, and can open its menu further left than the circle.
final class WideTapButton: UIButton {
    /// Distance from the circle's left edge back to where the menu's left edge goes.
    var menuInset: CGFloat = 0

    /// Only moves where the menu sits: it still grows out of the circle and shrinks back into it.
    override func menuAttachmentPoint(for configuration: UIContextMenuConfiguration) -> CGPoint {
        let usual = super.menuAttachmentPoint(for: configuration)
        return menuInset > 0 ? CGPoint(x: bounds.minX - menuInset, y: usual.y) : usual
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let extra = (ArrowMenuButton.tapSize - ArrowMenuButton.diameter) / 2
        return bounds.insetBy(dx: -extra, dy: -extra).contains(point)
    }
}
#endif
