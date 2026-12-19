import Foundation
import UIKit
import AsyncDisplayKit
import Display
import ComponentFlow
import SwiftSignalKit
import ContextUI
import NavigationBarComponent
import TelegramPresentationData
import NewsFeedSupport

/// One slider of the tuning panel.
struct NewsFeedTuningRow: Equatable {
    /// The mix's key (`EngineFeedMix`).
    let key: String
    let title: String
    /// An SF Symbol, or an emoji (a server topic's).
    enum Icon: Equatable {
        case symbol(String)
        case emoji(String)
    }
    let icon: Icon
}

/// The News header's leading button: sparkles, which open the tuning panel (FeedPrototype's "Tune Your Algorithm").
/// A bar button's content: the bar owns its taps, highlight and glass; the glyph takes the bar's button colour.
/// Also the header's Read Later button (`symbolName` "bookmark"), beside the Compact / Expanded switch, as Android's
/// News has its bookmarks item beside Tune.
final class NewsTuneButtonComponent: Component {
    typealias EnvironmentType = NavigationButtonEnvironment

    let symbolName: String

    init(symbolName: String = "sparkles") {
        self.symbolName = symbolName
    }

    static func ==(lhs: NewsTuneButtonComponent, rhs: NewsTuneButtonComponent) -> Bool {
        return lhs.symbolName == rhs.symbolName
    }

    final class View: UIView {
        private let imageView = UIImageView()
        private var symbolName: String?

        override init(frame: CGRect) {
            super.init(frame: frame)
            self.imageView.contentMode = .center
            self.addSubview(self.imageView)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func update(symbolName: String, availableSize: CGSize, environment: Environment<NavigationButtonEnvironment>) -> CGSize {
            if self.symbolName != symbolName {
                self.symbolName = symbolName
                self.imageView.image = UIImage(systemName: symbolName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 19.0, weight: .medium))?.withRenderingMode(.alwaysTemplate)
            }
            let theme = environment[NavigationButtonEnvironment.self].value.theme
            self.imageView.tintColor = theme.buttonColor
            let size = CGSize(width: 44.0, height: 44.0)
            self.imageView.frame = CGRect(origin: CGPoint(), size: size)
            return size
        }
    }

    func makeView() -> View {
        return View(frame: CGRect())
    }

    func update(view: View, availableSize: CGSize, state: EmptyComponentState, environment: Environment<NavigationButtonEnvironment>, transition: ComponentTransition) -> CGSize {
        return view.update(symbolName: self.symbolName, availableSize: availableSize, environment: environment)
    }
}

/// What Apply hands the screen: `apply` starts the work (store the mix, set the topics, reload For you) and completes
/// once the feed has reloaded; `ripple` runs the wave over the screen out of the checkmark; `close` folds the menu.
struct NewsFeedTuningActions {
    let openPremium: (() -> Void)?
    let apply: ([Double]) -> Signal<Never, NoError>
    let ripple: (UIView) -> Void
    let close: () -> Void
}

/// The tuning panel as a context menu's page (`ContextController.Items.Content.custom`), growing out of the sparkles
/// button: one slider per row, whose shares always add up to 100 % (`newsMixShares`: dragging one rescales the others in
/// the proportions they had when the finger came down), and Apply, which "thinks" in the panel
/// (`NewsFeedTuningAnalysisView`) until the feed has reloaded, then shows a checkmark, sends the wave and closes.
final class NewsFeedTuningContent: ContextControllerItemsContent {
    private let title: String
    private let subtitle: String
    private let rows: [NewsFeedTuningRow]
    private let shares: [Double]
    private let reduceMotion: Bool
    private let actions: NewsFeedTuningActions

    init(title: String, subtitle: String, rows: [NewsFeedTuningRow], shares: [Double], reduceMotion: Bool, actions: NewsFeedTuningActions) {
        self.title = title
        self.subtitle = subtitle
        self.rows = rows
        self.shares = shares
        self.reduceMotion = reduceMotion
        self.actions = actions
    }

    func node(requestUpdate: @escaping (ContainedViewLayoutTransition) -> Void, requestUpdateApparentHeight: @escaping (ContainedViewLayoutTransition) -> Void) -> ContextControllerItemsNode {
        let node = NewsFeedTuningNode(title: self.title, subtitle: self.subtitle, rows: self.rows, shares: self.shares, reduceMotion: self.reduceMotion, actions: self.actions)
        node.requestUpdate = requestUpdate
        return node
    }
}

private final class NewsFeedTuningNode: ASDisplayNode, ContextControllerItemsNode {
    private enum Metrics {
        static let inset: CGFloat = 18.0
        static let titleTop: CGFloat = 18.0
        static let rowHeight: CGFloat = 46.0
        static let iconWidth: CGFloat = 26.0
        static let nameGap: CGFloat = 10.0
        static let percentWidth: CGFloat = 44.0
        static let buttonTop: CGFloat = 12.0
        static let buttonHeight: CGFloat = 50.0
        static let iconPointSize: CGFloat = 17.0
        static let screenEdgeInset: CGFloat = 16.0
    }

    /// The analysis "thinks" at least this long, then until the feed has reloaded, at most `maxThinking`.
    private static let minThinking: Double = 2.4
    private static let maxThinking: Double = 10.0
    /// From `converge()` to the checkmark, from the checkmark to the wave, and the checkmark's stay before the menu folds.
    private static let convergeDuration: Double = 0.6
    private static let rippleDelay: Double = 0.3
    private static let checkmarkHold: Double = 1.5

    private final class Row {
        let iconView = UIImageView()
        let emojiLabel = UILabel()
        let nameLabel = UILabel()
        let slider = UISlider()
        let percentLabel = UILabel()
    }

    private let rows: [NewsFeedTuningRow]
    private var shares: [Double]
    /// The shares when the finger came down: the others are rescaled from these, not from the last frame.
    private var dragStartShares: [Double]
    private let reduceMotion: Bool
    private let actions: NewsFeedTuningActions
    private let selection = UISelectionFeedbackGenerator()
    private var analysisView: NewsFeedTuningAnalysisView?
    private let workDisposable = MetaDisposable()
    private var isWorkDone = false
    private var isThinkingLongEnough = false
    private var didConverge = false
    private var dragDetent = 0

    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private var rowViews: [Row] = []
    private let emptyLabel = UILabel()
    var requestUpdate: ((ContainedViewLayoutTransition) -> Void)?
    private let premiumNote = UIButton(type: .system)
    private let applyButton = HighlightTrackingButton()

    private(set) var apparentHeight: CGFloat = 0.0
    private var appliedTheme: PresentationTheme?

    init(title: String, subtitle: String, rows: [NewsFeedTuningRow], shares: [Double], reduceMotion: Bool, actions: NewsFeedTuningActions) {
        self.rows = rows
        self.shares = shares.count == rows.count ? shares : newsMixEvenShares(count: rows.count)
        self.dragStartShares = self.shares
        self.reduceMotion = reduceMotion
        self.actions = actions
        super.init()

        self.titleLabel.text = title
        self.titleLabel.font = Font.semibold(17.0)
        self.subtitleLabel.text = subtitle
        self.subtitleLabel.font = Font.regular(13.0)
        self.subtitleLabel.numberOfLines = 2
        self.emptyLabel.text = "Topics are still loading. Try again in a moment."
        self.emptyLabel.font = Font.regular(15.0)
        self.emptyLabel.numberOfLines = 0
        self.emptyLabel.textAlignment = .center
        self.emptyLabel.isHidden = !rows.isEmpty || actions.openPremium != nil
        self.premiumNote.titleLabel?.numberOfLines = 0
        self.premiumNote.titleLabel?.textAlignment = .center
        self.premiumNote.titleLabel?.font = Font.regular(14.0)
        self.premiumNote.isHidden = actions.openPremium == nil || !rows.isEmpty
        self.premiumNote.addTarget(self, action: #selector(self.premiumPressed), for: .touchUpInside)
        self.applyButton.isHidden = rows.isEmpty && actions.openPremium != nil
        self.applyButton.titleLabel?.font = Font.semibold(17.0)
        self.applyButton.layer.cornerRadius = Metrics.buttonHeight / 2.0
        self.applyButton.layer.cornerCurve = .continuous
        self.applyButton.isEnabled = !rows.isEmpty
        self.applyButton.addTarget(self, action: #selector(self.applyPressed), for: .touchUpInside)
        self.applyButton.highligthedChanged = { [weak self] highlighted in
            guard let self else {
                return
            }
            UIView.animate(withDuration: highlighted ? 0.12 : 0.3, delay: 0.0, usingSpringWithDamping: highlighted ? 1.0 : 0.6, initialSpringVelocity: 0.0, options: [.allowUserInteraction, .beginFromCurrentState], animations: {
                self.applyButton.transform = highlighted ? CGAffineTransform(scaleX: 0.96, y: 0.96) : .identity
            })
        }

        for (index, row) in rows.enumerated() {
            let views = Row()
            switch row.icon {
            case let .symbol(name):
                views.iconView.image = NewsFeedTuningNode.symbolImage(name)
                views.iconView.contentMode = .center
            case let .emoji(emoji):
                views.emojiLabel.text = emoji
                views.emojiLabel.font = Font.regular(19.0)
                views.emojiLabel.textAlignment = .center
            }
            views.nameLabel.text = row.title
            views.nameLabel.font = Font.regular(15.0)
            views.nameLabel.adjustsFontSizeToFitWidth = true
            views.nameLabel.minimumScaleFactor = 0.8
            views.percentLabel.font = Font.with(size: 15.0, weight: .medium, traits: .monospacedNumbers)
            views.percentLabel.textAlignment = .right
            views.slider.minimumValue = 0.0
            views.slider.maximumValue = 1.0
            views.slider.tag = index
            views.slider.value = Float(self.shares[index])
            views.slider.isContinuous = true
            views.slider.accessibilityLabel = row.title
            views.slider.addTarget(self, action: #selector(self.sliderTouchDown(_:)), for: .touchDown)
            views.slider.addTarget(self, action: #selector(self.sliderChanged(_:)), for: .valueChanged)
            self.rowViews.append(views)
        }
    }

    deinit {
        // The work goes on without the panel (the mix is stored, the feed reloads): only its completion is dropped.
        self.workDisposable.dispose()
    }

    private static func symbolImage(_ name: String) -> UIImage? {
        return UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: Metrics.iconPointSize, weight: .medium))?.withRenderingMode(.alwaysTemplate)
    }

    override func didLoad() {
        super.didLoad()
        self.view.addSubview(self.titleLabel)
        self.view.addSubview(self.subtitleLabel)
        self.view.addSubview(self.emptyLabel)
        for views in self.rowViews {
            self.view.addSubview(views.iconView)
            self.view.addSubview(views.emojiLabel)
            self.view.addSubview(views.nameLabel)
            self.view.addSubview(views.slider)
            self.view.addSubview(views.percentLabel)
        }
        self.view.addSubview(self.applyButton)
        self.view.addSubview(self.premiumNote)
        self.updatePercents()
    }

    func update(presentationData: PresentationData, constrainedWidth: CGFloat, maxHeight: CGFloat, bottomInset: CGFloat, transition: ContainedViewLayoutTransition) -> (cleanSize: CGSize, apparentHeight: CGFloat) {
        self.applyButton.setTitle(presentationData.strings.News_Tuning_Apply, for: .normal)
        let theme = presentationData.theme
        let note = NSMutableAttributedString(string: presentationData.strings.News_Tuning_Premium, attributes: [
            .foregroundColor: theme.contextMenu.primaryColor,
            .font: Font.regular(14.0)
        ])
        let link = (note.string as NSString).range(of: "Telegram Premium")
        if link.location != NSNotFound {
            note.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: link)
        }
        self.premiumNote.setAttributedTitle(note, for: .normal)
        if self.appliedTheme !== theme {
            self.appliedTheme = theme
            let primary = theme.contextMenu.primaryColor
            let secondary = theme.contextMenu.secondaryColor
            self.titleLabel.textColor = primary
            self.subtitleLabel.textColor = secondary
            self.emptyLabel.textColor = secondary
            for views in self.rowViews {
                views.iconView.tintColor = theme.list.itemAccentColor
                views.nameLabel.textColor = primary
                views.percentLabel.textColor = secondary
                views.slider.minimumTrackTintColor = theme.list.itemAccentColor
            }
            self.applyButton.backgroundColor = theme.list.itemCheckColors.fillColor
            self.applyButton.setTitleColor(theme.list.itemCheckColors.foregroundColor, for: .normal)
        }

        // Across the screen, as FeedPrototype's panel: the menu gives a custom page the screen's width and keeps a
        // reference menu 16 pt from the screen's edges (`actionsEdgeInset`), so wider would run off the right edge.
        let width = max(1.0, constrainedWidth - Metrics.screenEdgeInset * 2.0)
        let inset = Metrics.inset
        let textWidth = width - inset * 2.0
        let titleSize = self.titleLabel.sizeThatFits(CGSize(width: textWidth, height: 100.0))
        self.titleLabel.frame = CGRect(x: inset, y: Metrics.titleTop, width: textWidth, height: ceil(titleSize.height))
        let subtitleSize = self.subtitleLabel.sizeThatFits(CGSize(width: textWidth, height: 100.0))
        self.subtitleLabel.frame = CGRect(x: inset, y: self.titleLabel.frame.maxY + 2.0, width: textWidth, height: ceil(subtitleSize.height))

        var y = self.subtitleLabel.frame.maxY + 10.0
        if !self.emptyLabel.isHidden {
            let emptySize = self.emptyLabel.sizeThatFits(CGSize(width: textWidth, height: 200.0))
            self.emptyLabel.frame = CGRect(x: inset, y: y + 12.0, width: textWidth, height: ceil(emptySize.height))
            y = self.emptyLabel.frame.maxY + 12.0
        }
        let nameWidth = min(110.0, self.rowViews.map { ceil($0.nameLabel.sizeThatFits(CGSize(width: 200.0, height: 30.0)).width) }.max() ?? 0.0)
        for views in self.rowViews {
            let iconFrame = CGRect(x: inset, y: y, width: Metrics.iconWidth, height: Metrics.rowHeight)
            views.iconView.frame = iconFrame
            views.emojiLabel.frame = iconFrame
            let nameX = iconFrame.maxX + Metrics.nameGap
            views.nameLabel.frame = CGRect(x: nameX, y: y, width: nameWidth, height: Metrics.rowHeight)
            let percentX = width - inset - Metrics.percentWidth
            views.percentLabel.frame = CGRect(x: percentX, y: y, width: Metrics.percentWidth, height: Metrics.rowHeight)
            let sliderX = nameX + nameWidth + 10.0
            views.slider.frame = CGRect(x: sliderX, y: y, width: max(40.0, percentX - 8.0 - sliderX), height: Metrics.rowHeight)
            y += Metrics.rowHeight
        }
        y += Metrics.buttonTop
        self.applyButton.bounds = CGRect(x: 0.0, y: 0.0, width: textWidth, height: Metrics.buttonHeight)
        self.applyButton.center = CGPoint(x: width / 2.0, y: y + Metrics.buttonHeight / 2.0)
        if !self.applyButton.isHidden {
            y += Metrics.buttonHeight
        }
        if !self.premiumNote.isHidden {
            let height = max(44.0, ceil(self.premiumNote.titleLabel?.sizeThatFits(CGSize(width: textWidth, height: 200.0)).height ?? 0.0) + 12.0)
            self.premiumNote.frame = CGRect(x: inset, y: y, width: textWidth, height: height)
            y += height
        }
        y += inset

        let size = CGSize(width: width, height: min(y, maxHeight))
        self.apparentHeight = size.height
        self.analysisView?.frame = CGRect(origin: CGPoint(), size: size)
        return (size, size.height)
    }

    @objc private func sliderTouchDown(_ slider: UISlider) {
        self.dragStartShares = self.shares
        self.dragDetent = Int((self.shares[slider.tag] / 0.05).rounded())
        self.selection.prepare()
    }

    @objc private func sliderChanged(_ slider: UISlider) {
        let index = slider.tag
        self.shares = newsMixShares(start: self.dragStartShares, index: index, value: Double(slider.value))
        for (other, views) in self.rowViews.enumerated() where other != index {
            views.slider.setValue(Float(self.shares[other]), animated: false)
        }
        // A tick every 5 % of the dragged row, 0 and 100 included.
        let detent = Int((self.shares[index] / 0.05).rounded())
        if detent != self.dragDetent {
            self.dragDetent = detent
            self.selection.selectionChanged()
        }
        self.updatePercents()
    }

    private func updatePercents() {
        for (views, percent) in zip(self.rowViews, newsMixPercents(self.shares)) {
            views.percentLabel.text = "\(percent)%"
            views.slider.accessibilityValue = "\(percent)%"
        }
    }

    @objc private func premiumPressed() {
        self.actions.openPremium?()
    }

    /// Think, then apply: the rows fade, their icons fly into the analysis' ring, the work runs meanwhile; once it is
    /// done (and the ring has turned a while) the bubbles merge into the checkmark, the wave runs out of it and the menu
    /// folds. Closed meanwhile (a tap outside), the work still finishes: the mix is stored and the feed reloads.
    @objc private func applyPressed() {
        guard !self.rowViews.isEmpty, self.analysisView == nil, let theme = self.appliedTheme else {
            return
        }
        if self.actions.openPremium != nil {
            if !self.reduceMotion {
                self.applyButton.layer.addShakeAnimation()
            }
            if self.premiumNote.isHidden {
                self.premiumNote.isHidden = false
                self.requestUpdate?(.immediate)
            }
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        self.applyButton.isEnabled = false
        self.view.isUserInteractionEnabled = false

        let icons: [NewsFeedTuningAnalysisView.Icon] = self.rows.map { row in
            switch row.icon {
            case let .symbol(name):
                return .symbol(NewsFeedTuningNode.symbolImage(name))
            case let .emoji(emoji):
                return .emoji(emoji)
            }
        }
        let primary = theme.contextMenu.primaryColor
        let colors = NewsFeedTuningAnalysisView.Colors(
            accent: theme.list.itemAccentColor,
            icon: theme.list.itemAccentColor,
            glyph: primary,
            ring: primary.withAlphaComponent(0.12),
            caption: theme.contextMenu.secondaryColor,
            captionDone: primary,
            bubbleFill: primary.withAlphaComponent(0.08)
        )
        let analysis = NewsFeedTuningAnalysisView(icons: icons, feedIcon: UIImage(bundleImageName: "Chat List/Tabs/IconNews"), colors: colors)
        analysis.frame = self.view.bounds
        self.view.addSubview(analysis)
        self.analysisView = analysis

        // The icons fly out instead; everything else fades.
        var fading: [UIView] = [self.titleLabel, self.subtitleLabel, self.applyButton]
        for views in self.rowViews {
            fading.append(contentsOf: [views.nameLabel, views.slider, views.percentLabel])
        }
        UIView.animate(withDuration: 0.25, animations: {
            for view in fading {
                view.alpha = 0.0
            }
        })
        let sources = self.rowViews.map { views in
            return CGPoint(x: views.iconView.frame.midX, y: views.iconView.frame.midY)
        }
        for views in self.rowViews {
            views.iconView.isHidden = true
            views.emojiLabel.isHidden = true
        }
        analysis.start(from: sources, reduceMotion: self.reduceMotion)

        self.workDisposable.set((self.actions.apply(self.shares)
        |> timeout(NewsFeedTuningNode.maxThinking, queue: Queue.mainQueue(), alternate: .complete())
        |> deliverOnMainQueue).start(completed: { [weak self] in
            guard let self else {
                return
            }
            self.isWorkDone = true
            self.convergeIfReady()
        }))
        Queue.mainQueue().after(NewsFeedTuningNode.minThinking, { [weak self] in
            guard let self else {
                return
            }
            self.isThinkingLongEnough = true
            self.convergeIfReady()
        })
    }

    private func convergeIfReady() {
        guard self.isWorkDone, self.isThinkingLongEnough, !self.didConverge, let analysis = self.analysisView, analysis.window != nil else {
            return
        }
        self.didConverge = true
        analysis.converge()
        Queue.mainQueue().after(NewsFeedTuningNode.convergeDuration, { [weak self] in
            guard let self, let analysis = self.analysisView, analysis.window != nil else {
                return
            }
            analysis.finish()
            Queue.mainQueue().after(NewsFeedTuningNode.rippleDelay, { [weak self] in
                guard let self, let analysis = self.analysisView, analysis.window != nil else {
                    return
                }
                self.actions.ripple(analysis.checkmarkView)
                Queue.mainQueue().after(NewsFeedTuningNode.checkmarkHold, { [weak self] in
                    guard let self, self.view.window != nil else {
                        return
                    }
                    self.actions.close()
                })
            })
        })
    }
}
