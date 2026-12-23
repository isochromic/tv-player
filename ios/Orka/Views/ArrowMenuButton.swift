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

/// A clear button to lay over a word and the space for a round glass arrow at its right end. A tap anywhere on it
/// opens the menu, which lines up with the word's left edge and grows from the arrow.
///
/// UIKit, because a SwiftUI `Menu` animates its whole label: with "Home" in the label the word flew off with the arrow.
struct ArrowMenuButton: UIViewRepresentable {
    /// The circle is drawn at `diameter`, in the middle of a square of `tapSize` at the right end.
    static let diameter: CGFloat = 32
    static let tapSize: CGFloat = 44

    let sections: [ArrowMenuSection]
    let tint: Color
    let label: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ArrowMenuControl {
        let button = ArrowMenuControl(frame: .zero)
        button.accessibilityLabel = label
        return button
    }

    func updateUIView(_ button: ArrowMenuControl, context: Context) {
        context.coordinator.update(button, sections: sections, tint: tint)
    }

    /// Fills the space it is laid over.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ArrowMenuControl, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: Self.tapSize, height: Self.tapSize))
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

/// The clear button with the glass circle in it.
final class ArrowMenuControl: UIButton {
    private let circle = UIButton(type: .system)
    /// Invisible strip under the row that the menu grows out of. The system puts the open menu at the strip's top left
    /// corner and starts the animation at its middle, so it begins at the word's left edge and is centered on the arrow.
    private let menuOrigin = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        var clear = UIButton.Configuration.plain()
        clear.background.backgroundColor = .clear
        configuration = clear
        showsMenuAsPrimaryAction = true
        preferredMenuElementOrder = .fixed

        var glass = UIButton.Configuration.glass()
        glass.cornerStyle = .capsule
        glass.contentInsets = .zero
        glass.baseForegroundColor = .white
        glass.image = UIImage(systemName: "chevron.down",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .bold))
        circle.configuration = glass
        circle.isUserInteractionEnabled = false
        circle.isAccessibilityElement = false
        menuOrigin.isUserInteractionEnabled = false
        addSubview(circle)
        addSubview(menuOrigin)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let d = ArrowMenuButton.diameter
        circle.bounds = CGRect(x: 0, y: 0, width: d, height: d)
        circle.center = CGPoint(x: bounds.maxX - ArrowMenuButton.tapSize / 2, y: bounds.midY)
        menuOrigin.frame = CGRect(x: 0, y: bounds.maxY, width: 2 * circle.center.x, height: 16)
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                         configuration: UIContextMenuConfiguration,
                                         highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        menuPreview
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                         configuration: UIContextMenuConfiguration,
                                         dismissalPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        menuPreview
    }

    private var menuPreview: UITargetedPreview? {
        guard window != nil else { return nil }
        let look = UIPreviewParameters()
        look.backgroundColor = .clear
        look.shadowPath = UIBezierPath()
        look.visiblePath = UIBezierPath(roundedRect: menuOrigin.bounds, cornerRadius: menuOrigin.bounds.height / 2)
        return UITargetedPreview(view: menuOrigin, parameters: look)
    }
}
#endif
