import SnapKit
import Then
import UIKit
import XrashReport

/// A rounded count pill shared by the process inbox and detail count rows.
final class CountCapsuleView: UIView {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.do {
            // Monospaced, so a column of capsules does not jitter by a digit.
            $0.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(
                for: .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
            )
            $0.textAlignment = .center
            $0.adjustsFontForContentSizeCategory = true
            // The label has an intrinsic width; the capsule around it does not.
            $0.setContentCompressionResistancePriority(.required, for: .horizontal)
            $0.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        }
        addSubview(label)
        label.snp.makeConstraints { make in
            make.top.bottom.equalToSuperview().inset(2)
            make.leading.trailing.equalToSuperview().inset(8)
            make.width.greaterThanOrEqualTo(12)
        }
        configure(count: 0)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // A capsule, at whatever height the text size asks for.
        layer.cornerRadius = bounds.height / 2
    }

    func configure(count: Int, highlighted: Bool = false) {
        label.text = count.formatted()
        backgroundColor = highlighted ? .tintColor : .tertiarySystemFill
        label.textColor = highlighted ? .white : .secondaryLabel
    }
}

/// A process row in the inbox: the newest report's icon and words, and how
/// many reports are filed under the name. `ReportRowCell`'s metrics, with the
/// count capsule where that row keeps its date — a date and a capsule side by
/// side left the reason nothing to be read in.
final class ProcessInboxCell: UITableViewCell {
    static let reuseIdentifier = "process"

    private let iconView = ReportIconView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let countCapsule = CountCapsuleView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        accessoryType = .disclosureIndicator
        // These rows sit in the same column as a report's, drawn the same way.
        configurationUpdateHandler = ReportRowCell.groupedBackgroundHandler
        // And read the same way: one sentence, not an icon, two labels and a
        // bare number one stop at a time. A cell is not an accessibility
        // element until it is told to be, and the label `configure` assembles
        // is read only once it is one. The capsule is a drawn shape and the
        // disclosure indicator belongs to the cell, so no control is lost.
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
        for label in [titleLabel, subtitleLabel] {
            label.adjustsFontForContentSizeCategory = true
        }
        let names = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel]).then {
            $0.axis = .vertical
            $0.spacing = 4
        }
        let content = UIStackView(arrangedSubviews: [iconView, names, countCapsule]).then {
            $0.alignment = .center
            $0.spacing = 10
        }
        contentView.addSubview(content)
        iconView.snp.makeConstraints { $0.size.equalTo(ReportIconView.size) }
        content.snp.makeConstraints { make in
            make.leading.trailing.equalTo(contentView.layoutMarginsGuide)
            make.top.bottom.equalToSuperview().inset(13)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func configure(with row: ProcessInboxRow) {
        iconView.configure(with: row.latest)
        titleLabel.text = row.name
        // A reason the list has not decoded yet is remembered as an empty
        // string, which would leave the subtitle ending in a separator.
        let reason = row.latestReason?.isEmpty == false ? row.latestReason : nil
        subtitleLabel.text = [ReportFormat.date(row.latest.date), reason]
            .compactMap(\.self)
            .joined(separator: " · ")
        // The number is how many reports there are, not how many are unread;
        // the tint is what says some of them have not been read.
        countCapsule.configure(count: row.count, highlighted: row.hasUnread)
        accessibilityLabel = [
            row.name,
            subtitleLabel.text,
            String(inflecting: "^[\(row.count) report](inflect: true)"),
            row.hasUnread ? String(localized: "Unread") : nil,
        ].compactMap(\.self).joined(separator: ", ")
    }
}
