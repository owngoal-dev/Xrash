import AlertController
import SnapKit
import Then
import UIKit

/// The last welcome page, and only for someone the system has not asked yet:
/// what a crash notification looks like, and the button that asks.
///
/// The system's prompt is one sentence over two buttons and can be shown once.
/// Asked cold, behind a sheet that has just gone away, it is a question about
/// nothing; asked from here it is the answer to a page that has just shown
/// what is on offer. The second page's skeleton — the same stack at the same
/// margin over the same action bar — with a notification drawn where the
/// stages were.
final class WelcomeNotificationsController: WelcomePageViewController {
    private let onFinish: () -> Void

    init(onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
        // The pass behind this page is over; there is nothing to go back to.
        super.init(primaryActionTitle: String(localized: "Turn On Notifications"), hidesBackButton: true)
    }

    override func didTapPrimaryAction() {
        turnOn()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupLayout()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // A swipe would leave the switch in Settings on and the system never
        // asked. Both buttons are an answer; the sheet's edge is not.
        navigationController?.isModalInPresentation = true
    }

    // MARK: Answers

    /// The switch in Settings is what the answer becomes, either way: a
    /// refusal leaves it off rather than on and silent.
    private func turnOn() {
        Task { [weak self] in
            let granted = await CrashNotice.shared.requestAuthorization()
            AppSettings.shared.changePreferences { $0.notifiesOnNewReports = granted }
            self?.onFinish()
        }
    }

    /// Nothing is asked, so the system can still be asked later — from the
    /// switch in Settings, which is where this leaves it, off.
    private func decline() {
        AppSettings.shared.changePreferences { $0.notifiesOnNewReports = false }
        onFinish()
    }

    // MARK: Layout

    private func setupLayout() {
        addHeader(
            title: String(localized: "Notifications"),
            intro: ReportFormat.announcementSummary,
            shrinksTitle: true
        )
        // The drawn notification says what one is; nothing under it repeats it.
        stackView.addArrangedSubview(WelcomeNoticePreview())

        // The way out that asks nothing, where the page before kept its
        // gauge: over the button, and quieter than it.
        let later = UIButton(type: .system).then {
            var configuration = UIButton.Configuration.plain()
            configuration.title = String(localized: "Not Now")
            configuration.baseForegroundColor = WelcomeStyle.detailColor
            $0.configuration = configuration
            $0.titleLabel?.font = WelcomeStyle.detailFont
            $0.addAction(UIAction { [weak self] _ in self?.decline() }, for: .touchUpInside)
        }

        installPageLayout(accessory: later, accessorySpacing: 8) { x in
            // Under the content it belongs to, which is the safe area's.
            x.centerX.equalTo(view.safeAreaLayoutGuide)
            x.bottom.equalTo(actionBar.snp.top).offset(-8)
        }
    }
}

/// A notification as it will arrive, drawn rather than described: this app's
/// icon, `Dopamine Crashed`, and the list row's line under it.
private final class WelcomeNoticePreview: UIView {
    init() {
        super.init(frame: .zero)
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 22
        layer.cornerCurve = .continuous
        isAccessibilityElement = false

        let icon = UIImageView(image: AlertControllerConfiguration.alertImage).then {
            $0.contentMode = .scaleAspectFill
            $0.layer.cornerRadius = 9
            $0.layer.cornerCurve = .continuous
            $0.clipsToBounds = true
        }
        let title = UILabel().then {
            // The words the notification itself uses, from the same key.
            $0.text = String(localized: "\("Dopamine") Crashed")
            $0.font = WelcomeStyle.featureTitleFont
            $0.adjustsFontForContentSizeCategory = true
            $0.textColor = WelcomeStyle.titleColor
        }
        let time = UILabel().then {
            $0.text = ReportFormat.date(Date())
            $0.font = WelcomeStyle.detailFont
            $0.adjustsFontForContentSizeCategory = true
            $0.textColor = WelcomeStyle.detailColor
            $0.setContentHuggingPriority(.required, for: .horizontal)
            $0.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let body = UILabel().then {
            // A report's own words are in no language.
            $0.text = "EXC_CRASH (SIGABRT) · 0.2.0 (43)"
            $0.font = WelcomeStyle.detailFont
            $0.adjustsFontForContentSizeCategory = true
            $0.textColor = WelcomeStyle.titleColor
            $0.lineBreakMode = .byTruncatingTail
        }
        let headline = UIStackView(arrangedSubviews: [title, time]).then {
            $0.axis = .horizontal
            $0.spacing = 8
            $0.alignment = .firstBaseline
        }
        let words = UIStackView(arrangedSubviews: [headline, body]).then {
            $0.axis = .vertical
            $0.spacing = 2
            $0.alignment = .fill
        }
        let content = UIStackView(arrangedSubviews: [icon, words]).then {
            $0.axis = .horizontal
            $0.spacing = 12
            $0.alignment = .center
        }
        addSubview(content)
        icon.snp.makeConstraints { x in
            x.width.height.equalTo(38)
        }
        content.snp.makeConstraints { x in
            x.edges.equalToSuperview().inset(14)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }
}
