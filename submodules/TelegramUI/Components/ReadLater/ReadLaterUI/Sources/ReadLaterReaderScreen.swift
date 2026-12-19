import Foundation
import UIKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import AccountContext
import TelegramStringFormatting
import ReadLaterModel

/// The saved text, offline, in a selectable text view: the size of its type set with A− and A+ (kept for the account),
/// spoilers hidden until revealed, Open Message for the original, and the place it was read to kept for next time.
public final class ReadLaterReaderScreen: ViewController {
    private let context: AccountContext
    private var entry: ReadLaterEntry
    private var presentationData: PresentationData

    private var readerNode: ReadLaterReaderNode {
        return self.displayNode as! ReadLaterReaderNode
    }

    public init(context: AccountContext, entry: ReadLaterEntry) {
        self.context = context
        // The list may show an entry older than the store's: the reader's place is the stored one.
        let stored = ReadLaterStore.shared(context: context).state.entry(entry.key)
        self.entry = stored?.savedAt == entry.savedAt ? stored! : entry
        self.presentationData = context.sharedContext.currentPresentationData.with { $0 }

        super.init(navigationBarPresentationData: NavigationBarPresentationData(presentationData: self.presentationData))

        self.title = self.entry.title
        self.navigationPresentation = .default
    }

    required init(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override public func loadDisplayNode() {
        let store = ReadLaterStore.shared(context: self.context)
        self.displayNode = ReadLaterReaderNode(presentationData: self.presentationData, entry: self.entry, fontSize: store.state.fontSize, fontSizeChanged: { fontSize in
            store.setFontSize(fontSize)
        }, openMessage: { [weak self] in
            self?.openMessage()
        })
        self.displayNodeDidLoad()
    }

    override public func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if self.isNodeLoaded, let position = self.readerNode.position(), position != self.entry.position {
            ReadLaterStore.shared(context: self.context).setPosition(self.entry.key, savedAt: self.entry.savedAt, position: position)
            self.entry.position = position
        }
    }

    override public func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        self.readerNode.containerLayoutUpdated(layout, navigationHeight: self.navigationLayout(layout: layout).navigationFrame.maxY, transition: transition)
    }

    private func openMessage() {
        let context = self.context
        let messageId = self.entry.key.engineMessageId
        let _ = (context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: messageId.peerId))
        |> deliverOnMainQueue).startStandalone(next: { [weak self] peer in
            guard let self, let peer, let navigationController = self.navigationController as? NavigationController else {
                return
            }
            context.sharedContext.navigateToChatController(NavigateToChatControllerParams(navigationController: navigationController, context: context, chatLocation: .peer(peer), subject: .message(id: .id(messageId), highlight: ChatControllerSubject.MessageHighlight(quote: nil), timecode: nil, setupReply: false), keepStack: .always))
        })
    }
}

private final class ReadLaterReaderNode: ASDisplayNode {
    private let presentationData: PresentationData
    private let entry: ReadLaterEntry
    private let fontSizeChanged: (Int) -> Void
    private let openMessage: () -> Void

    private let textView: UITextView
    private let dateLabel = UILabel()
    private let toolbar = UIView()
    private let toolbarSeparator = UIView()
    private let smallerButton = UIButton(type: .system)
    private let largerButton = UIButton(type: .system)
    private let revealButton = UIButton(type: .system)
    private let openButton = UIButton(type: .system)

    private var fontSize: Int
    private var revealed = false
    private var validLayout: (ContainerViewLayout, CGFloat)?
    private var pendingPosition: Int?

    init(presentationData: PresentationData, entry: ReadLaterEntry, fontSize: Int, fontSizeChanged: @escaping (Int) -> Void, openMessage: @escaping () -> Void) {
        self.presentationData = presentationData
        self.entry = entry
        self.fontSize = fontSize
        self.fontSizeChanged = fontSizeChanged
        self.openMessage = openMessage
        // TextKit 1: the reader's place is measured with the layout manager.
        if #available(iOS 16.0, *) {
            self.textView = UITextView(usingTextLayoutManager: false)
        } else {
            self.textView = UITextView()
        }
        self.pendingPosition = entry.position

        super.init()

        let theme = presentationData.theme
        self.backgroundColor = theme.list.plainBackgroundColor

        self.textView.isEditable = false
        self.textView.isSelectable = true
        self.textView.backgroundColor = .clear
        self.textView.alwaysBounceVertical = true
        self.textView.textContainerInset = UIEdgeInsets(top: 52.0, left: 18.0, bottom: 36.0, right: 18.0)
        self.textView.contentInsetAdjustmentBehavior = .never
        self.textView.tintColor = theme.list.itemAccentColor

        self.dateLabel.font = Font.regular(14.0)
        self.dateLabel.textColor = theme.list.itemSecondaryTextColor
        self.dateLabel.text = stringForMediumDate(timestamp: Int32(entry.savedAt), strings: presentationData.strings, dateTimeFormat: presentationData.dateTimeFormat)
        self.textView.addSubview(self.dateLabel)

        self.toolbar.backgroundColor = theme.rootController.navigationBar.opaqueBackgroundColor
        self.toolbarSeparator.backgroundColor = theme.rootController.navigationBar.separatorColor

        let strings = presentationData.strings
        for (button, title, size) in [(self.smallerButton, "A−", 16.0), (self.largerButton, "A+", 21.0), (self.revealButton, strings.ReadLater_RevealSpoilers, 15.0), (self.openButton, strings.ReadLater_OpenMessage, 15.0)] as [(UIButton, String, CGFloat)] {
            button.setTitle(title, for: .normal)
            button.titleLabel?.font = Font.semibold(size)
            button.tintColor = theme.list.itemAccentColor
            self.toolbar.addSubview(button)
        }
        self.smallerButton.accessibilityLabel = strings.ReadLater_Smaller
        self.largerButton.accessibilityLabel = strings.ReadLater_Larger
        self.revealButton.isHidden = !entry.hasSpoilers
        self.smallerButton.addTarget(self, action: #selector(self.smallerPressed), for: .touchUpInside)
        self.largerButton.addTarget(self, action: #selector(self.largerPressed), for: .touchUpInside)
        self.revealButton.addTarget(self, action: #selector(self.revealPressed), for: .touchUpInside)
        self.openButton.addTarget(self, action: #selector(self.openPressed), for: .touchUpInside)

        self.updateText()
    }

    override func didLoad() {
        super.didLoad()
        self.view.addSubview(self.textView)
        self.view.addSubview(self.toolbar)
        self.toolbar.addSubview(self.toolbarSeparator)
    }

    private func updateText() {
        self.textView.attributedText = readLaterAttributedText(entry: self.entry, revealed: self.revealed, fontSize: CGFloat(self.fontSize), theme: self.presentationData.theme)
        self.smallerButton.isEnabled = self.fontSize > ReadLaterState.fontSizes.lowerBound
        self.largerButton.isEnabled = self.fontSize < ReadLaterState.fontSizes.upperBound
    }

    /// The first character of the line on top of the text's view, in UTF-16 units.
    func position() -> Int? {
        guard self.validLayout != nil else {
            return nil
        }
        let layoutManager = self.textView.layoutManager
        let y = self.textView.contentOffset.y - self.textView.textContainerInset.top
        if y <= 0.0 {
            return 0
        }
        let glyphIndex = layoutManager.glyphIndex(for: CGPoint(x: 0.0, y: y), in: self.textView.textContainer)
        var lineRange = NSRange()
        layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &lineRange)
        return layoutManager.characterIndexForGlyph(at: lineRange.location)
    }

    private func scrollTo(position: Int) {
        let length = (self.textView.text as NSString).length
        if position <= 0 || length == 0 {
            self.textView.contentOffset = CGPoint()
            return
        }
        let layoutManager = self.textView.layoutManager
        layoutManager.ensureLayout(for: self.textView.textContainer)
        let glyphIndex = layoutManager.glyphIndexForCharacter(at: min(position, length - 1))
        let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
        let maxOffset = max(0.0, self.textView.contentSize.height - self.textView.bounds.height)
        self.textView.contentOffset = CGPoint(x: 0.0, y: min(maxOffset, lineRect.minY + self.textView.textContainerInset.top))
    }

    private func relayoutKeepingPosition(_ update: () -> Void) {
        let position = self.position() ?? 0
        update()
        self.textView.layoutIfNeeded()
        self.scrollTo(position: position)
    }

    @objc private func smallerPressed() {
        self.resize(self.fontSize - 2)
    }

    @objc private func largerPressed() {
        self.resize(self.fontSize + 2)
    }

    private func resize(_ size: Int) {
        let clamped = min(ReadLaterState.fontSizes.upperBound, max(ReadLaterState.fontSizes.lowerBound, size))
        if clamped == self.fontSize {
            return
        }
        self.relayoutKeepingPosition {
            self.fontSize = clamped
            self.updateText()
        }
        self.fontSizeChanged(clamped)
    }

    @objc private func revealPressed() {
        self.relayoutKeepingPosition {
            self.revealed = true
            self.updateText()
        }
        self.revealButton.isHidden = true
        if let (layout, navigationHeight) = self.validLayout {
            self.containerLayoutUpdated(layout, navigationHeight: navigationHeight, transition: .immediate)
        }
    }

    @objc private func openPressed() {
        self.openMessage()
    }

    func containerLayoutUpdated(_ layout: ContainerViewLayout, navigationHeight: CGFloat, transition: ContainedViewLayoutTransition) {
        self.validLayout = (layout, navigationHeight)

        let toolbarHeight: CGFloat = 49.0 + layout.intrinsicInsets.bottom
        let toolbarFrame = CGRect(x: 0.0, y: layout.size.height - toolbarHeight, width: layout.size.width, height: toolbarHeight)
        transition.updateFrame(view: self.toolbar, frame: toolbarFrame)
        self.toolbarSeparator.frame = CGRect(x: 0.0, y: 0.0, width: layout.size.width, height: UIScreenPixel)

        let sideInset = layout.safeInsets.left + 8.0
        var x = sideInset
        for button in [self.smallerButton, self.largerButton] {
            button.frame = CGRect(x: x, y: 0.0, width: 52.0, height: 49.0)
            x += 52.0
        }
        let openWidth = ceil(self.openButton.sizeThatFits(CGSize(width: 300.0, height: 49.0)).width) + 16.0
        self.openButton.frame = CGRect(x: layout.size.width - layout.safeInsets.right - 8.0 - openWidth, y: 0.0, width: openWidth, height: 49.0)
        if !self.revealButton.isHidden {
            let revealWidth = max(0.0, self.openButton.frame.minX - x - 8.0)
            self.revealButton.frame = CGRect(x: x, y: 0.0, width: revealWidth, height: 49.0)
        }

        let textFrame = CGRect(x: 0.0, y: navigationHeight, width: layout.size.width, height: toolbarFrame.minY - navigationHeight)
        let sideTextInset = 18.0 + max(layout.safeInsets.left, layout.safeInsets.right)
        self.textView.textContainerInset = UIEdgeInsets(top: 44.0, left: sideTextInset, bottom: 36.0, right: sideTextInset)
        let sizeChanged = self.textView.frame.size != textFrame.size
        let position = sizeChanged ? (self.pendingPosition ?? self.position()) : nil
        self.textView.frame = textFrame
        self.dateLabel.frame = CGRect(x: sideTextInset + 5.0, y: 14.0, width: layout.size.width - sideTextInset * 2.0, height: 20.0)
        if let position {
            self.textView.layoutIfNeeded()
            self.scrollTo(position: position)
            self.pendingPosition = nil
        }
    }
}

/// The entry's text with its styles: bold, italic, underline, strikethrough, code in a monospaced face, quotes set in.
/// Spoilers stay masked until `revealed`.
func readLaterAttributedText(entry: ReadLaterEntry, revealed: Bool, fontSize: CGFloat, theme: PresentationTheme) -> NSAttributedString {
    let text = revealed ? entry.text : entry.maskedText
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = floor(fontSize * 0.3)
    let result = NSMutableAttributedString(string: text, attributes: [
        .font: UIFont.systemFont(ofSize: fontSize),
        .foregroundColor: theme.list.itemPrimaryTextColor,
        .paragraphStyle: paragraph
    ])
    let length = result.length
    func addTraits(_ traits: UIFontDescriptor.SymbolicTraits, in range: NSRange) {
        result.enumerateAttribute(.font, in: range) { value, subrange, _ in
            guard let font = value as? UIFont else {
                return
            }
            let combined = font.fontDescriptor.symbolicTraits.union(traits)
            if let descriptor = font.fontDescriptor.withSymbolicTraits(combined) {
                result.addAttribute(.font, value: UIFont(descriptor: descriptor, size: fontSize), range: subrange)
            }
        }
    }
    for range in entry.ranges {
        let nsRange = NSRange(location: range.start, length: range.length)
        if nsRange.location + nsRange.length > length {
            continue
        }
        switch range.style {
        case .bold:
            addTraits(.traitBold, in: nsRange)
        case .italic:
            addTraits(.traitItalic, in: nsRange)
        case .underline:
            result.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: nsRange)
        case .strike:
            result.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: nsRange)
        case .code:
            result.addAttribute(.font, value: UIFont.monospacedSystemFont(ofSize: fontSize * 0.92, weight: .regular), range: nsRange)
        case .quote:
            let quote = NSMutableParagraphStyle()
            quote.lineSpacing = paragraph.lineSpacing
            quote.firstLineHeadIndent = 16.0
            quote.headIndent = 16.0
            result.addAttribute(.paragraphStyle, value: quote, range: nsRange)
            result.addAttribute(.foregroundColor, value: theme.list.itemSecondaryTextColor, range: nsRange)
        case .spoiler:
            if !revealed {
                result.addAttribute(.foregroundColor, value: theme.list.itemSecondaryTextColor, range: nsRange)
            }
        }
    }
    return result
}
