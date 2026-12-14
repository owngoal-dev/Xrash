import SnapKit
import Then
import UIKit

/// One line of editable text in a form: the bundle's title.
final class FormTextFieldCell: UITableViewCell {
    static let reuseIdentifier = "FormTextFieldCell"

    let textField = UITextField().then {
        $0.font = .preferredFont(forTextStyle: .body)
        $0.adjustsFontForContentSizeCategory = true
        $0.clearButtonMode = .whileEditing
        $0.returnKeyType = .done
        $0.autocorrectionType = .no
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        contentView.addSubview(textField)
        textField.snp.makeConstraints { make in
            make.edges.equalTo(contentView.layoutMarginsGuide)
            make.height.greaterThanOrEqualTo(28)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }
}

/// The notes field: several lines, growing with what is typed, with the
/// placeholder UITextView still does not have of its own.
final class FormTextViewCell: UITableViewCell, UITextViewDelegate {
    static let reuseIdentifier = "FormTextViewCell"

    /// Called as the text changes so the table can grow the row.
    var onChange: ((String) -> Void)?

    let textView = UITextView().then {
        $0.font = .preferredFont(forTextStyle: .body)
        $0.adjustsFontForContentSizeCategory = true
        $0.isScrollEnabled = false
        $0.backgroundColor = .clear
        $0.textContainerInset = .zero
        $0.textContainer.lineFragmentPadding = 0
    }

    private let placeholderLabel = UILabel().then {
        $0.font = .preferredFont(forTextStyle: .body)
        $0.adjustsFontForContentSizeCategory = true
        $0.textColor = .placeholderText
        $0.numberOfLines = 0
        // It sits over the text view and names it; read on its own it would be
        // a second stop saying the same thing.
        $0.isAccessibilityElement = false
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        textView.delegate = self
        contentView.addSubview(textView)
        contentView.addSubview(placeholderLabel)
        textView.snp.makeConstraints { make in
            make.edges.equalTo(contentView.layoutMarginsGuide)
            make.height.greaterThanOrEqualTo(66)
        }
        placeholderLabel.snp.makeConstraints { make in
            make.top.leading.trailing.equalTo(textView)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func configure(text: String, placeholder: String) {
        textView.text = text
        textView.accessibilityLabel = placeholder
        placeholderLabel.text = placeholder
        placeholderLabel.isHidden = !text.isEmpty
    }

    func textViewDidChange(_ textView: UITextView) {
        placeholderLabel.isHidden = !textView.text.isEmpty
        onChange?(textView.text)
    }
}

final class FormSwitchCell: UITableViewCell {
    static let reuseIdentifier = "FormSwitchCell"

    var onChange: ((Bool) -> Void)?

    private let control = UISwitch()

    override init(style _: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: .value1, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        accessoryView = control
        control.addTarget(self, action: #selector(switched), for: .valueChanged)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func configure(title: String, detail: String?, detailIsDescription: Bool, isOn: Bool) {
        var content = defaultContentConfiguration()
        content.text = title
        content.secondaryText = detail
        content.prefersSideBySideTextAndSecondaryText = !detailIsDescription
        content.secondaryTextProperties.font = .preferredFont(forTextStyle: detailIsDescription ? .subheadline : .body)
        content.secondaryTextProperties.color = .secondaryLabel
        contentConfiguration = content
        control.isOn = isOn
    }

    @objc private func switched() {
        onChange?(control.isOn)
    }
}
