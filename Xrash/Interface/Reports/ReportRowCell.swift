import SnapKit
import Then
import UIKit
import XrashReport

/// A report row: the app's icon, what died, why, and when. Shaped after
/// Inspector's process row, which is the same question about a process
/// that is still alive.
final class ReportRowCell: UITableViewCell {
    static let reuseIdentifier = "report"
    private static let unreadDotSize: CGFloat = 12

    /// In a split view's primary column the system fills a selected row with
    /// the accent colour, and this app's accent is red: a selected report
    /// looked like an error. The ordinary grey, everywhere — and named
    /// outright in both states, or the column's own material shows through the
    /// row, accent tint and all. Every row of that column is drawn this way,
    /// so the decision is made once, here.
    static let groupedBackgroundHandler: UITableViewCell.ConfigurationUpdateHandler = { cell, state in
        var background = UIBackgroundConfiguration.listGroupedCell().updated(for: state)
        background.backgroundColor = state.isSelected || state.isHighlighted
            ? .systemGray4
            : .secondarySystemGroupedBackground
        cell.backgroundConfiguration = background
    }

    private let iconView = ReportIconView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let dateLabel = UILabel()
    private let unreadDot = UIView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        accessoryType = .disclosureIndicator
        configurationUpdateHandler = { [weak self] cell, state in
            Self.groupedBackgroundHandler(cell, state)
            self?.unreadDot.layer.borderColor = cell.backgroundConfiguration?.backgroundColor?
                .resolvedColor(with: cell.traitCollection).cgColor
        }
        // The row is one sentence, not an icon, two labels and a date read one
        // stop at a time: a cell is not an accessibility element until it is
        // told to be, and the label `configure` assembles is read only once it
        // is one. The disclosure indicator is drawn by the cell rather than
        // being a control of its own, so nothing here loses its touch target.
        isAccessibilityElement = true

        titleLabel.do {
            $0.font = .preferredFont(forTextStyle: .body)
            $0.lineBreakMode = .byTruncatingTail
        }
        subtitleLabel.do {
            $0.font = .preferredFont(forTextStyle: .footnote)
            $0.textColor = .secondaryLabel
            $0.lineBreakMode = .byTruncatingTail
        }
        dateLabel.do {
            $0.font = .preferredFont(forTextStyle: .footnote)
            $0.textColor = .secondaryLabel
            $0.textAlignment = .right
            // The date keeps its width; a long process name gives way instead.
            $0.setContentCompressionResistancePriority(.required, for: .horizontal)
            $0.setContentHuggingPriority(.required, for: .horizontal)
        }
        for label in [titleLabel, subtitleLabel, dateLabel] {
            label.adjustsFontForContentSizeCategory = true
        }
        unreadDot.do {
            $0.backgroundColor = .tintColor
            $0.layer.cornerRadius = Self.unreadDotSize / 2
            $0.layer.borderWidth = 2
            $0.isAccessibilityElement = false
        }

        let names = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel]).then {
            $0.axis = .vertical
            $0.spacing = 4
        }
        let content = UIStackView(arrangedSubviews: [iconView, names, dateLabel]).then {
            $0.alignment = .center
            $0.spacing = 10
        }
        contentView.addSubview(content)
        contentView.addSubview(unreadDot)
        iconView.snp.makeConstraints { $0.size.equalTo(ReportIconView.size) }
        content.snp.makeConstraints { make in
            make.leading.trailing.equalTo(contentView.layoutMarginsGuide)
            make.top.bottom.equalToSuperview().inset(13)
        }
        unreadDot.snp.makeConstraints { make in
            make.size.equalTo(Self.unreadDotSize)
            make.centerY.equalTo(iconView.snp.top).offset(2)
            make.centerX.equalTo(iconView.snp.trailing).offset(-2)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func configure(with state: ReportRowState) {
        configure(
            with: state.summary,
            subtitle: ReportFormat.subtitle(for: state.summary, reason: state.reason),
            isUnread: state.isUnread
        )
        accessoryType = .disclosureIndicator
    }

    func configure(with summary: ReportSummary, subtitle: String? = nil, isUnread: Bool = false) {
        accessoryView = nil
        accessoryType = .none
        selectionStyle = .default
        iconView.configure(with: summary)
        titleLabel.text = summary.processName
        subtitleLabel.text = subtitle ?? ReportFormat.subtitle(for: summary, reason: nil)
        dateLabel.text = ReportFormat.date(summary.date)
        unreadDot.isHidden = !isUnread
        accessibilityLabel = [
            summary.processName,
            subtitleLabel.text,
            dateLabel.text,
            isUnread ? String(localized: "Unread") : nil,
        ].compactMap(\.self).joined(separator: ", ")
    }
}
