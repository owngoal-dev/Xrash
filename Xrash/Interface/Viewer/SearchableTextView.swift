import UIKit
import XrashReport

/// Read-only TextKit 1 viewer with a visible-range line-number gutter and
/// Explorer-style gold search masks drawn independently of text selection.
final class SearchableTextView: UITextView {
    /// Immutable styled document built off the main thread before handoff.
    struct PreparedDocument: @unchecked Sendable {
        let rawText: String
        let tokens: [JSONSyntaxToken]
        let lineStarts: [Int]
        let attributedText: NSAttributedString
        let theme: ScaledEditorTheme

        init(
            text: String,
            tokens: [JSONSyntaxToken],
            theme: ScaledEditorTheme,
            kern: CGFloat,
            lineHeightMultiplier: CGFloat
        ) {
            rawText = text
            self.tokens = tokens
            lineStarts = Self.computeLineStarts(in: text)
            self.theme = theme

            let paragraph = NSMutableParagraphStyle()
            paragraph.lineHeightMultiple = lineHeightMultiplier
            paragraph.lineBreakMode = .byWordWrapping

            let baseAttributes: [NSAttributedString.Key: Any] = [
                .font: theme.font,
                .foregroundColor: theme.textColor,
                .kern: kern,
                .paragraphStyle: paragraph,
            ]
            let attributed = NSMutableAttributedString(string: text, attributes: baseAttributes)
            let utf16Length = attributed.length
            if !tokens.isEmpty, utf16Length > 0 {
                attributed.beginEditing()
                for token in tokens where NSMaxRange(token.range) <= utf16Length {
                    attributed.addAttribute(
                        .foregroundColor,
                        value: theme.textColor(for: token.kind),
                        range: token.range
                    )
                }
                attributed.endEditing()
            }
            attributedText = attributed
        }

        private static func computeLineStarts(in text: String) -> [Int] {
            var starts = [0]
            let units = ContiguousArray(text.utf16)
            let count = units.count
            var i = 0
            while i < count {
                let unit = units[i]
                if unit == 0x0A { // '\n'
                    starts.append(i + 1)
                } else if unit == 0x0D { // '\r'
                    if i + 1 >= count || units[i + 1] != 0x0A {
                        starts.append(i + 1)
                    }
                }
                i += 1
            }
            return starts
        }
    }

    private static let numberedInsets = UIEdgeInsets(top: 8, left: 4, bottom: 8, right: 4)
    private static let unnumberedInsets = UIEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
    fileprivate static let gutterLeadingPadding: CGFloat = 8
    fileprivate static let gutterTrailingPadding: CGFloat = 6

    var kern: CGFloat = 0.3 {
        didSet {
            guard kern != oldValue, textStorage.length > 0 else { return }
            let range = NSRange(location: 0, length: textStorage.length)
            textStorage.beginEditing()
            textStorage.addAttribute(.kern, value: kern, range: range)
            textStorage.endEditing()
            gutterView.setNeedsDisplay()
        }
    }

    var lineHeightMultiplier: CGFloat = 1.2 {
        didSet {
            guard lineHeightMultiplier != oldValue, textStorage.length > 0 else { return }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineHeightMultiple = lineHeightMultiplier
            paragraph.lineBreakMode = .byWordWrapping
            let range = NSRange(location: 0, length: textStorage.length)
            textStorage.beginEditing()
            textStorage.addAttribute(.paragraphStyle, value: paragraph, range: range)
            textStorage.endEditing()
            gutterView.setNeedsDisplay()
            refreshSearchHighlights()
        }
    }

    var gutterMinimumCharacterCount = 3 {
        didSet {
            guard gutterMinimumCharacterCount != oldValue else { return }
            updateGutterMetrics()
        }
    }

    var showLineNumbers = false {
        didSet {
            guard showLineNumbers != oldValue else { return }
            updateGutterMetrics()
        }
    }

    var isLineWrappingEnabled = true {
        didSet {
            guard isLineWrappingEnabled != oldValue else { return }
            updateLineWrapping()
            setNeedsLayout()
            gutterView.setNeedsDisplay()
            refreshSearchHighlights()
        }
    }

    var theme: ScaledEditorTheme {
        get { storedTheme }
        set {
            let previous = storedTheme
            guard newValue != previous else { return }
            storedTheme = newValue
            applyTheme(from: previous)
        }
    }

    var searchMatches: [NSRange] = [] {
        didSet { refreshSearchHighlights() }
    }

    var currentMatch: Int? {
        didSet { refreshSearchHighlights() }
    }

    override var selectedRange: NSRange {
        didSet {
            if showLineNumbers {
                gutterView.setNeedsDisplay()
            }
        }
    }

    override var selectedTextRange: UITextRange? {
        didSet {
            if showLineNumbers {
                gutterView.setNeedsDisplay()
            }
        }
    }

    fileprivate var lineStarts = [0]
    private var storedTheme = ScaledEditorTheme.theme(for: .current)
    private var rawText = ""
    private var tokens: [JSONSyntaxToken] = []
    private var gutterWidth: CGFloat = 0

    private let gutterView = GutterView()
    private let matchesLayer = CAShapeLayer()
    private let currentLayer = CAShapeLayer()
    private var pendingHighlightUpdate: DispatchWorkItem?
    private var previousViewportSize = CGSize.zero
    private var previousViewportInsets = UIEdgeInsets.zero

    convenience init() {
        self.init(frame: .zero, textContainer: nil)
    }

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        if let textContainer {
            super.init(frame: frame, textContainer: textContainer)
        } else {
            // Build an explicit TextKit 1 stack so iOS 15–27 and Mac Catalyst
            // share one layout engine without triggering TextKit 2 fallback.
            let storage = NSTextStorage()
            let manager = NSLayoutManager()
            manager.allowsNonContiguousLayout = true
            let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            manager.addTextContainer(container)
            storage.addLayoutManager(manager)
            super.init(frame: frame, textContainer: container)
        }
        configure()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    private func configure() {
        isEditable = false
        isSelectable = true
        spellCheckingType = .no
        autocorrectionType = .no
        autocapitalizationType = .none
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        dataDetectorTypes = []
        showsHorizontalScrollIndicator = false
        alwaysBounceVertical = true
        alwaysBounceHorizontal = false
        backgroundColor = theme.backgroundColor

        gutterView.textView = self
        gutterView.isHidden = !showLineNumbers
        gutterView.layer.zPosition = 10
        addSubview(gutterView)

        updateGutterMetrics()
        updateLineWrapping()
    }

    func applyPreparedDocument(_ document: PreparedDocument) {
        rawText = document.rawText
        tokens = document.tokens
        lineStarts = document.lineStarts
        storedTheme = document.theme
        backgroundColor = document.theme.backgroundColor
        indicatorStyle = document.theme.userInterfaceStyle == .dark ? .white : .default

        textStorage.setAttributedString(document.attributedText)
        selectedRange = NSRange(location: 0, length: 0)
        updateGutterMetrics()
        setNeedsLayout()
        gutterView.setNeedsDisplay()
        refreshSearchHighlights()
    }

    func applyPreparedDocument(text: String, tokens: [JSONSyntaxToken], theme: ScaledEditorTheme) {
        let document = PreparedDocument(
            text: text,
            tokens: tokens,
            theme: theme,
            kern: kern,
            lineHeightMultiplier: lineHeightMultiplier
        )
        applyPreparedDocument(document)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Wrapping removes horizontal scrolling, including an offset left by
        // navigating to a match in an unwrapped line.
        if isLineWrappingEnabled {
            let targetWidth = max(1, bounds.width - textContainerInset.left - textContainerInset.right)
            if bounds.width > 0, abs(textContainer.size.width - targetWidth) > 0.5 {
                textContainer.size = CGSize(width: targetWidth, height: CGFloat.greatestFiniteMagnitude)
            }
            if contentOffset.x != 0 {
                contentOffset.x = 0
            }
        }
        if showLineNumbers {
            gutterView.frame = CGRect(
                x: bounds.minX,
                y: bounds.minY,
                width: gutterWidth,
                height: bounds.height
            )
            gutterView.setNeedsDisplay()
        }
        if bounds.size != previousViewportSize || adjustedContentInset != previousViewportInsets {
            previousViewportSize = bounds.size
            previousViewportInsets = adjustedContentInset
            // The stack can resize without laying out its controller's root
            // view. Handle keyboard/rotation changes where the size changes.
            revealCurrentMatch(animated: false)
        }
        guard !searchMatches.isEmpty, pendingHighlightUpdate == nil else { return }
        // Like explorer, coalesce scrolling/layout updates to 10 draws per second.
        let update = DispatchWorkItem { [weak self] in
            self?.pendingHighlightUpdate = nil
            self?.refreshSearchHighlights()
        }
        pendingHighlightUpdate = update
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: update)
    }

    func revealCurrentMatch(animated: Bool = true) {
        guard let currentMatch, searchMatches.indices.contains(currentMatch) else { return }
        let range = searchMatches[currentMatch]
        guard NSMaxRange(range) <= textStorage.length else { return }
        let previousOffset = contentOffset
        // Lay out the target without selecting text or taking keyboard focus.
        scrollRangeToVisible(range)
        guard let start = position(from: beginningOfDocument, offset: range.location),
              let end = position(from: start, offset: range.length),
              let textRange = textRange(from: start, to: end) else { return }
        let rect = firstRect(for: textRange)
        guard !rect.isNull, !rect.isInfinite else { return }
        let inset = adjustedContentInset
        let height = bounds.height - inset.top - inset.bottom
        var target = contentOffset
        let bottom = max(-inset.top, contentSize.height - bounds.height + inset.bottom)
        target.y = min(bottom, max(-inset.top, rect.midY - inset.top - height / 2))
        if isLineWrappingEnabled {
            target.x = -inset.left
        } else if showLineNumbers, rect.minX < target.x + gutterWidth {
            target.x = max(-inset.left, rect.minX - gutterWidth - 8)
        }
        setContentOffset(previousOffset, animated: false)
        setContentOffset(target, animated: animated && !UIAccessibility.isReduceMotionEnabled)
        refreshSearchHighlights()
    }

    func refreshSearchHighlights() {
        pendingHighlightUpdate?.cancel()
        pendingHighlightUpdate = nil
        if matchesLayer.superlayer == nil {
            let gold = UIColor(red: 241 / 255, green: 196 / 255, blue: 15 / 255, alpha: 1)
            matchesLayer.fillColor = gold.withAlphaComponent(0.33).cgColor
            currentLayer.fillColor = gold.withAlphaComponent(0.66).cgColor
            layer.addSublayer(matchesLayer)
            layer.addSublayer(currentLayer)
        }
        let matchesPath = UIBezierPath()
        let currentPath = UIBezierPath()
        var viewport = bounds.inset(by: adjustedContentInset)
        if showLineNumbers {
            let gutterEdge = bounds.minX + gutterWidth
            if viewport.minX < gutterEdge {
                let delta = gutterEdge - viewport.minX
                viewport.origin.x = gutterEdge
                viewport.size.width = max(0, viewport.size.width - delta)
            }
        }
        if !searchMatches.isEmpty, textStorage.length > 0, viewport.width > 0, viewport.height > 0 {
            let lineHeight = max(1, theme.font.lineHeight * lineHeightMultiplier)
            var drawn = Set<NSRange>()
            // Ask only for the characters crossing each visible line fragment.
            // A single bounding range would include offscreen text in long lines.
            for y in stride(from: viewport.minY, through: viewport.maxY, by: lineHeight / 2) {
                guard let start = closestPosition(to: CGPoint(x: viewport.minX, y: y)),
                      let end = closestPosition(to: CGPoint(x: viewport.maxX, y: y)) else { continue }
                let lower = offset(from: beginningOfDocument, to: start)
                let upper = offset(from: beginningOfDocument, to: end)
                var index = ReportTextSearch.firstMatch(in: searchMatches, after: max(0, lower - 1))
                while index < searchMatches.count, searchMatches[index].location <= upper {
                    let match = searchMatches[index]
                    // Clip before asking TextKit for geometry, so a multiline
                    // match cannot force layout of the rest of the document.
                    let range = NSIntersectionRange(match, NSRange(location: lower, length: max(0, upper - lower)))
                    if range.length > 0, NSMaxRange(range) <= textStorage.length, drawn.insert(range).inserted,
                       let from = position(from: beginningOfDocument, offset: range.location),
                       let to = position(from: from, offset: range.length),
                       let textRange = textRange(from: from, to: to)
                    {
                        for selection in selectionRects(for: textRange) {
                            let rect = selection.rect.intersection(viewport)
                            guard !rect.isNull, rect.width > 0, rect.height > 0 else { continue }
                            let path = UIBezierPath(roundedRect: rect, cornerRadius: rect.height * 0.2)
                            (index == currentMatch ? currentPath : matchesPath).append(path)
                        }
                    }
                    index += 1
                }
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        matchesLayer.path = matchesPath.cgPath
        currentLayer.path = currentPath.cgPath
        CATransaction.commit()
    }

    private func applyTheme(from previous: ScaledEditorTheme) {
        backgroundColor = theme.backgroundColor
        indicatorStyle = theme.userInterfaceStyle == .dark ? .white : .default

        let utf16Length = textStorage.length
        if utf16Length > 0 {
            let savedOffset = contentOffset
            let savedSelection = selectedRange
            let fullRange = NSRange(location: 0, length: utf16Length)
            let fontChanged = theme.font != previous.font
            let paletteChanged = theme.userInterfaceStyle != previous.userInterfaceStyle

            if fontChanged || paletteChanged {
                textStorage.beginEditing()
                if fontChanged {
                    textStorage.addAttribute(.font, value: theme.font, range: fullRange)
                }
                if paletteChanged {
                    textStorage.addAttribute(.foregroundColor, value: theme.textColor, range: fullRange)
                    for token in tokens where NSMaxRange(token.range) <= utf16Length {
                        textStorage.addAttribute(
                            .foregroundColor,
                            value: theme.textColor(for: token.kind),
                            range: token.range
                        )
                    }
                }
                textStorage.endEditing()
            }

            let clampedLocation = min(savedSelection.location, utf16Length)
            let clampedLength = min(savedSelection.length, utf16Length - clampedLocation)
            selectedRange = NSRange(location: clampedLocation, length: clampedLength)

            let inset = adjustedContentInset
            let maxY = max(-inset.top, contentSize.height - bounds.height + inset.bottom)
            let maxX = max(-inset.left, contentSize.width - bounds.width + inset.right)
            let clampedOffset = CGPoint(
                x: isLineWrappingEnabled ? -inset.left : min(maxX, max(-inset.left, savedOffset.x)),
                y: min(maxY, max(-inset.top, savedOffset.y))
            )
            setContentOffset(clampedOffset, animated: false)
        }

        updateGutterMetrics()
        gutterView.setNeedsDisplay()
        refreshSearchHighlights()
    }

    private func updateGutterMetrics() {
        if showLineNumbers {
            let digits = max(gutterMinimumCharacterCount, String(max(1, lineStarts.count)).count)
            let digitWidth = ("8" as NSString).size(withAttributes: [.font: theme.lineNumberFont]).width
            let scale = max(1, window?.screen.scale ?? traitCollection.displayScale)
            let hairline = 1 / scale
            gutterWidth = ceil(
                digitWidth * CGFloat(digits)
                    + Self.gutterLeadingPadding
                    + Self.gutterTrailingPadding
                    + hairline
            )
            var insets = Self.numberedInsets
            insets.left += gutterWidth
            if textContainerInset != insets {
                textContainerInset = insets
            }
        } else {
            gutterWidth = 0
            if textContainerInset != Self.unnumberedInsets {
                textContainerInset = Self.unnumberedInsets
            }
        }
        gutterView.isHidden = !showLineNumbers
        updateLineWrapping()
        setNeedsLayout()
        gutterView.setNeedsDisplay()
    }

    private func updateLineWrapping() {
        if isLineWrappingEnabled {
            textContainer.widthTracksTextView = true
            if bounds.width > 0 {
                let width = max(1, bounds.width - textContainerInset.left - textContainerInset.right)
                textContainer.size = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
            }
            if contentOffset.x != 0 {
                contentOffset.x = 0
            }
        } else {
            textContainer.widthTracksTextView = false
            textContainer.size = CGSize(
                width: CGFloat.greatestFiniteMagnitude,
                height: CGFloat.greatestFiniteMagnitude
            )
        }
    }

    fileprivate func lineIndex(forUTF16Offset offset: Int) -> Int {
        var lower = 0
        var upper = lineStarts.count
        while lower + 1 < upper {
            let middle = lower + (upper - lower) / 2
            if lineStarts[middle] <= offset {
                lower = middle
            } else {
                upper = middle
            }
        }
        return lower
    }
}

private final class GutterView: UIView {
    weak var textView: SearchableTextView?

    private static let rightAlignedParagraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.alignment = .right
        return style
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isOpaque = true
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func draw(_ rect: CGRect) {
        guard let textView, let context = UIGraphicsGetCurrentContext() else { return }
        let theme = textView.theme
        context.setFillColor(theme.gutterBackgroundColor.cgColor)
        context.fill(rect)

        let scale = max(1, window?.screen.scale ?? traitCollection.displayScale)
        let hairlineWidth = 1 / scale
        context.setFillColor(theme.gutterHairlineColor.cgColor)
        context.fill(CGRect(x: bounds.width - hairlineWidth, y: rect.minY, width: hairlineWidth, height: rect.height))

        let storageLength = textView.textStorage.length
        guard storageLength > 0 else { return }

        let containerTop = textView.bounds.minY - textView.textContainerInset.top
        let clampedTop = max(0, containerTop)
        let visibleHeight = max(0, containerTop + textView.bounds.height - clampedTop)
        guard visibleHeight > 0 else { return }

        let layoutManager = textView.layoutManager
        let textContainer = textView.textContainer
        let queryRect = CGRect(x: 0, y: clampedTop, width: max(1, textView.bounds.width), height: visibleHeight)
        let visibleGlyphs = layoutManager.glyphRange(forBoundingRect: queryRect, in: textContainer)

        let normalAttributes: [NSAttributedString.Key: Any] = [
            .font: theme.lineNumberFont,
            .foregroundColor: theme.lineNumberColor,
            .paragraphStyle: Self.rightAlignedParagraph,
        ]
        let selectedAttributes: [NSAttributedString.Key: Any] = [
            .font: theme.lineNumberFont,
            .foregroundColor: theme.selectedLineNumberColor,
            .paragraphStyle: Self.rightAlignedParagraph,
        ]

        let selectedRange = textView.selectedRange
        let hasSelection = selectedRange.length > 0
        let selectedStartLine = hasSelection ? textView.lineIndex(forUTF16Offset: selectedRange.location) : -1
        let selectedEndLine = hasSelection
            ? textView.lineIndex(forUTF16Offset: max(selectedRange.location, NSMaxRange(selectedRange) - 1))
            : -1

        let numberX = SearchableTextView.gutterLeadingPadding
        let numberWidth = max(
            0,
            bounds.width - SearchableTextView.gutterLeadingPadding - SearchableTextView.gutterTrailingPadding - hairlineWidth
        )
        let numberHeight = ceil(theme.lineNumberFont.lineHeight)
        let baselineOffset = theme.font.ascender - theme.lineNumberFont.ascender
        let yShift = textView.textContainerInset.top - textView.bounds.minY
        let lineStarts = textView.lineStarts

        var lastDrawnLine = -1
        if visibleGlyphs.length > 0 {
            layoutManager.enumerateLineFragments(forGlyphRange: visibleGlyphs) { fragmentRect, _, _, glyphRange, _ in
                let charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
                let lineIndex = textView.lineIndex(forUTF16Offset: charRange.location)
                guard lineIndex < lineStarts.count,
                      charRange.location == lineStarts[lineIndex],
                      lineIndex != lastDrawnLine else { return }
                lastDrawnLine = lineIndex
                let drawY = fragmentRect.minY + yShift + baselineOffset
                let isSelected = hasSelection && lineIndex >= selectedStartLine && lineIndex <= selectedEndLine
                let attributes = isSelected ? selectedAttributes : normalAttributes
                ("\(lineIndex + 1)" as NSString).draw(
                    in: CGRect(x: numberX, y: drawY, width: numberWidth, height: numberHeight),
                    withAttributes: attributes
                )
            }
        }

        let extraRect = layoutManager.extraLineFragmentRect
        if extraRect.height > 0 {
            let trailingLine = lineStarts.count - 1
            let drawY = extraRect.minY + yShift + baselineOffset
            if trailingLine > lastDrawnLine, drawY + numberHeight >= rect.minY, drawY <= rect.maxY {
                let isSelected = hasSelection && trailingLine >= selectedStartLine && trailingLine <= selectedEndLine
                let attributes = isSelected ? selectedAttributes : normalAttributes
                ("\(trailingLine + 1)" as NSString).draw(
                    in: CGRect(x: numberX, y: drawY, width: numberWidth, height: numberHeight),
                    withAttributes: attributes
                )
            }
        }
    }
}
