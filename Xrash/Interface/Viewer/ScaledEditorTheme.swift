import UIKit
import XrashReport

/// Light (Tomorrow) and Dark (One Dark) viewer palettes scaled with Dynamic Type.
///
/// Re-derive whenever the trait collection or text scale changes so the viewer
/// follows system appearance and accessibility sizes live.
struct ScaledEditorTheme: Sendable, Equatable {
    static let baseSize: CGFloat = 13

    /// Light and dark. Re-derive this whenever the trait collection changes: a
    /// theme chosen once at load leaves the viewer in the wrong palette the
    /// moment the system flips.
    static func theme(for traits: UITraitCollection, scale: CGFloat = 1) -> ScaledEditorTheme {
        let pointSize = UIFontMetrics(forTextStyle: .body)
            .scaledValue(for: baseSize * scale, compatibleWith: traits)
        if traits.userInterfaceStyle == .dark {
            return ScaledEditorTheme(
                userInterfaceStyle: .dark,
                pointSize: pointSize,
                backgroundColor: rgb(0x282C34),
                textColor: rgb(0xABB2BF),
                gutterBackgroundColor: rgb(0x363941),
                gutterHairlineColor: .opaqueSeparator,
                lineNumberColor: rgb(0xABB2BF, alpha: 0.5),
                selectedLineBackgroundColor: rgb(0x363941),
                selectedLineNumberColor: rgb(0xABB2BF),
                stringColor: rgb(0x98C379),
                numberColor: rgb(0xE5C07B),
                commentColor: rgb(0x787D87)
            )
        }
        return ScaledEditorTheme(
            userInterfaceStyle: .light,
            pointSize: pointSize,
            backgroundColor: rgb(0xFFFFFF),
            textColor: rgb(0x4D4D4C),
            gutterBackgroundColor: rgb(0xEFEFEF),
            gutterHairlineColor: rgb(0x8E908C),
            lineNumberColor: rgb(0x4D4D4C, alpha: 0.5),
            selectedLineBackgroundColor: rgb(0xEFEFEF),
            selectedLineNumberColor: rgb(0x4D4D4C),
            stringColor: rgb(0x718C00),
            numberColor: rgb(0xF5871F),
            commentColor: rgb(0x8E908C)
        )
    }

    let userInterfaceStyle: UIUserInterfaceStyle
    let font: UIFont
    let lineNumberFont: UIFont
    let backgroundColor: UIColor
    let textColor: UIColor
    let gutterBackgroundColor: UIColor
    let gutterHairlineColor: UIColor
    let lineNumberColor: UIColor
    let selectedLineBackgroundColor: UIColor
    let selectedLineNumberColor: UIColor
    let stringColor: UIColor
    let numberColor: UIColor
    let commentColor: UIColor

    private init(
        userInterfaceStyle: UIUserInterfaceStyle,
        pointSize: CGFloat,
        backgroundColor: UIColor,
        textColor: UIColor,
        gutterBackgroundColor: UIColor,
        gutterHairlineColor: UIColor,
        lineNumberColor: UIColor,
        selectedLineBackgroundColor: UIColor,
        selectedLineNumberColor: UIColor,
        stringColor: UIColor,
        numberColor: UIColor,
        commentColor: UIColor
    ) {
        self.userInterfaceStyle = userInterfaceStyle
        font = .monospacedSystemFont(ofSize: pointSize, weight: .regular)
        lineNumberFont = .monospacedSystemFont(ofSize: max(9, pointSize - 2), weight: .regular)
        self.backgroundColor = backgroundColor
        self.textColor = textColor
        self.gutterBackgroundColor = gutterBackgroundColor
        self.gutterHairlineColor = gutterHairlineColor
        self.lineNumberColor = lineNumberColor
        self.selectedLineBackgroundColor = selectedLineBackgroundColor
        self.selectedLineNumberColor = selectedLineNumberColor
        self.stringColor = stringColor
        self.numberColor = numberColor
        self.commentColor = commentColor
    }

    func textColor(for kind: JSONSyntaxTokenKind) -> UIColor {
        switch kind {
        case .key, .string:
            stringColor
        case .number:
            numberColor
        case .comment:
            commentColor
        }
    }

    private static func rgb(_ value: UInt32, alpha: CGFloat = 1) -> UIColor {
        UIColor(
            red: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: alpha
        )
    }
}
