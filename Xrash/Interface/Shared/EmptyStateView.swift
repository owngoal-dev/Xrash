import SnapKit
import Then
import UIKit

/// `UIContentUnavailableConfiguration` is iOS 17. This is the same thing for
/// the floor this app claims, and it is the only one: loading, empty, no
/// results and "can't read that" all look alike because they are one view.
/// Meant to be a table's `backgroundView`.
final class EmptyStateView: UIView {
    enum Content: Equatable {
        case loading(String)
        case message(symbolName: String, title: String, description: String?, actionTitle: String?)

        static func noResults(_ description: String) -> Self {
            .message(
                symbolName: "magnifyingglass",
                title: String(localized: "No Results"),
                description: description,
                actionTitle: nil
            )
        }
    }

    let content: Content
    private let action: () -> Void
    private let stack = UIStackView()

    init(_ content: Content, action: @escaping () -> Void = {}) {
        self.content = content
        self.action = action
        super.init(frame: .zero)

        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        arrangedViews().forEach(stack.addArrangedSubview)
        addSubview(stack)
        updateContentLayout()
    }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        updateContentLayout()
    }

    private func updateContentLayout() {
        // UITableView stretches its background over the bars too, and gives
        // it no safe-area insets. The table's guide is the visible list area.
        let guide = (superview as? UITableView)?.safeAreaLayoutGuide ?? safeAreaLayoutGuide
        stack.snp.remakeConstraints { make in
            make.center.equalTo(guide)
            make.leading.greaterThanOrEqualTo(guide).offset(24)
            make.trailing.lessThanOrEqualTo(guide).offset(-24)
            make.width.lessThanOrEqualTo(420)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    private func arrangedViews() -> [UIView] {
        switch content {
        case let .loading(text):
            let spinner = UIActivityIndicatorView(style: .medium).then { $0.startAnimating() }
            return [spinner, label(text, style: .subheadline, color: .secondaryLabel)]
        case let .message(symbolName, title, description, actionTitle):
            let titleFont = UIFont.preferredFont(forTextStyle: .title3).withWeight(.semibold)
            let symbol = UIImageView(
                image: UIImage(
                    systemName: symbolName,
                    withConfiguration: UIImage.SymbolConfiguration(font: titleFont)
                )
            ).then {
                $0.tintColor = .secondaryLabel
                // The title below says what the symbol stands for.
                $0.isAccessibilityElement = false
            }
            let titleLabel = label(title, style: .title3, color: .label).then { $0.font = titleFont }
            var views: [UIView] = [symbol, titleLabel]
            if let description {
                views.append(label(description, style: .subheadline, color: .secondaryLabel))
            }
            if let actionTitle {
                let button = UIButton(type: .system).then {
                    $0.setTitle(actionTitle, for: .normal)
                    $0.titleLabel?.font = .preferredFont(forTextStyle: .body)
                    $0.titleLabel?.adjustsFontForContentSizeCategory = true
                    $0.addTarget(self, action: #selector(performAction), for: .touchUpInside)
                }
                views.append(button)
            }
            return views
        }
    }

    private func label(_ text: String, style: UIFont.TextStyle, color: UIColor) -> UILabel {
        UILabel().then {
            $0.text = text
            $0.font = .preferredFont(forTextStyle: style)
            $0.adjustsFontForContentSizeCategory = true
            $0.textColor = color
            $0.textAlignment = .center
            $0.numberOfLines = 0
        }
    }

    @objc private func performAction() {
        action()
    }
}

extension UITableView {
    /// Swaps the background only when what it says changes, so a refresh does
    /// not restart the spinner or rebuild the view under the user's finger.
    func setEmptyState(_ content: EmptyStateView.Content?, action: @escaping () -> Void = {}) {
        guard (backgroundView as? EmptyStateView)?.content != content else { return }
        backgroundView = content.map { EmptyStateView($0, action: action) }
    }
}

extension UITableViewCell {
    /// Configures a row as a tinted action with a leading symbol.
    func configureAction(
        title: String,
        symbol: String,
        tint: UIColor? = nil,
        accessoryType: UITableViewCell.AccessoryType = .none
    ) {
        var content = defaultContentConfiguration()
        let color = tint ?? .tintColor
        content.text = title
        content.textProperties.color = color
        content.image = UIImage(systemName: symbol)
        content.imageProperties.tintColor = color
        contentConfiguration = content
        self.accessoryType = accessoryType
        accessoryView = nil
        selectionStyle = .default
    }
}

extension UISearchResultsUpdating where Self: UIViewController {
    @discardableResult
    func installSearch(
        placeholder: String,
        hidesWhenScrolling: Bool = true
    ) -> UISearchController {
        let search = UISearchController(searchResultsController: nil)
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = placeholder
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = hidesWhenScrolling
        definesPresentationContext = true
        return search
    }
}

extension UIFont {
    /// The same size and Dynamic Type scaling, at another weight.
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let descriptor = fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: weight],
        ])
        return UIFont(descriptor: descriptor, size: pointSize)
    }
}
