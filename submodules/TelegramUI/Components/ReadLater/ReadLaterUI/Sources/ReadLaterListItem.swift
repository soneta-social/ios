import Foundation
import UIKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import ItemListUI
import AvatarNode
import AccountContext
import TelegramStringFormatting
import ReadLaterModel

/// A saved message in the list: the chat's avatar and title, when it was saved, three lines of its text (spoilers
/// masked) and a dot while unread. Swiping offers Mark as Read / Unread and Delete.
final class ReadLaterListItem: ListViewItem, ItemListItem {
    let presentationData: ItemListPresentationData
    let context: AccountContext
    let entry: ReadLaterEntry
    let peer: EnginePeer?
    let sectionId: ItemListSectionId
    let action: () -> Void
    let toggleRead: () -> Void
    let remove: () -> Void

    let selectable: Bool = true

    init(presentationData: ItemListPresentationData, context: AccountContext, entry: ReadLaterEntry, peer: EnginePeer?, sectionId: ItemListSectionId, action: @escaping () -> Void, toggleRead: @escaping () -> Void, remove: @escaping () -> Void) {
        self.presentationData = presentationData
        self.context = context
        self.entry = entry
        self.peer = peer
        self.sectionId = sectionId
        self.action = action
        self.toggleRead = toggleRead
        self.remove = remove
    }

    func nodeConfiguredForParams(async: @escaping (@escaping () -> Void) -> Void, params: ListViewItemLayoutParams, synchronousLoads: Bool, neighbors: ListViewItemNeighbors, completion: @escaping (ListViewItemNode, @escaping () -> (Signal<Void, NoError>?, (ListViewItemApply) -> Void)) -> Void) {
        async {
            let node = ReadLaterListItemNode()
            let (layout, apply) = node.asyncLayout()(self, params, itemListNeighbors(item: self, topFacet: neighbors.previous?.base(ItemListNeighborFacet.self), bottomFacet: neighbors.next?.base(ItemListNeighborFacet.self)))
            node.contentSize = layout.contentSize
            node.insets = layout.insets
            Queue.mainQueue().async {
                completion(node, {
                    return (nil, { _ in apply(synchronousLoads, false) })
                })
            }
        }
    }

    func updateNode(async: @escaping (@escaping () -> Void) -> Void, node: @escaping () -> ListViewItemNode, params: ListViewItemLayoutParams, neighbors: ListViewItemNeighbors, animation: ListViewItemUpdateAnimation, completion: @escaping (ListViewItemNodeLayout, @escaping (ListViewItemApply) -> Void) -> Void) {
        Queue.mainQueue().async {
            if let nodeValue = node() as? ReadLaterListItemNode {
                let makeLayout = nodeValue.asyncLayout()
                var animated = true
                if case .None = animation {
                    animated = false
                }
                async {
                    let (layout, apply) = makeLayout(self, params, itemListNeighbors(item: self, topFacet: neighbors.previous?.base(ItemListNeighborFacet.self), bottomFacet: neighbors.next?.base(ItemListNeighborFacet.self)))
                    Queue.mainQueue().async {
                        completion(layout, { _ in
                            apply(false, animated)
                        })
                    }
                }
            }
        }
    }

    func selected(listView: ListView) {
        listView.clearHighlightAnimated(true)
        self.action()
    }
}

private let avatarSize: CGFloat = 40.0

final class ReadLaterListItemNode: ItemListRevealOptionsItemNode, ItemListItemNode {
    private let backgroundNode: ASDisplayNode
    private let topStripeNode: ASDisplayNode
    private let bottomStripeNode: ASDisplayNode
    private let highlightedBackgroundNode: ASDisplayNode
    private let maskNode: ASImageNode

    private let avatarNode: AvatarNode
    private let titleNode: TextNode
    private let dateNode: TextNode
    private let previewNode: TextNode
    private let unreadNode: ASImageNode

    private var item: ReadLaterListItem?
    private var layoutParams: ListViewItemLayoutParams?
    private var isHighlighted = false

    var tag: ItemListItemTag? {
        return nil
    }

    init() {
        self.backgroundNode = ASDisplayNode()
        self.backgroundNode.isLayerBacked = true
        self.topStripeNode = ASDisplayNode()
        self.topStripeNode.isLayerBacked = true
        self.bottomStripeNode = ASDisplayNode()
        self.bottomStripeNode.isLayerBacked = true
        self.highlightedBackgroundNode = ASDisplayNode()
        self.highlightedBackgroundNode.isLayerBacked = true
        self.maskNode = ASImageNode()
        self.maskNode.isUserInteractionEnabled = false

        self.avatarNode = AvatarNode(font: avatarPlaceholderFont(size: 16.0))
        self.avatarNode.isUserInteractionEnabled = false
        self.titleNode = TextNode()
        self.titleNode.isUserInteractionEnabled = false
        self.dateNode = TextNode()
        self.dateNode.isUserInteractionEnabled = false
        self.previewNode = TextNode()
        self.previewNode.isUserInteractionEnabled = false
        self.unreadNode = ASImageNode()
        self.unreadNode.isUserInteractionEnabled = false
        self.unreadNode.displaysAsynchronously = false

        super.init(layerBacked: false, rotated: false, seeThrough: false)

        self.isAccessibilityElement = true

        self.addSubnode(self.avatarNode)
        self.addSubnode(self.titleNode)
        self.addSubnode(self.dateNode)
        self.addSubnode(self.previewNode)
        self.addSubnode(self.unreadNode)
    }

    func asyncLayout() -> (_ item: ReadLaterListItem, _ params: ListViewItemLayoutParams, _ neighbors: ItemListNeighbors) -> (ListViewItemNodeLayout, (Bool, Bool) -> Void) {
        let makeTitleLayout = TextNode.asyncLayout(self.titleNode)
        let makeDateLayout = TextNode.asyncLayout(self.dateNode)
        let makePreviewLayout = TextNode.asyncLayout(self.previewNode)
        let currentItem = self.item

        return { [weak self] item, params, neighbors in
            let theme = item.presentationData.theme
            let baseSize = item.presentationData.fontSize.itemListBaseFontSize
            let updatedTheme = currentItem?.presentationData.theme !== theme ? theme : nil

            let leftInset: CGFloat = params.leftInset + 16.0 + avatarSize + 12.0
            let rightInset: CGFloat = params.rightInset + 16.0
            let unreadWidth: CGFloat = item.entry.isRead ? 0.0 : 16.0
            let textWidth = max(1.0, params.width - leftInset - rightInset)

            let title = item.peer.flatMap { $0.displayTitle(strings: item.presentationData.strings, displayOrder: item.presentationData.nameDisplayOrder) } ?? item.entry.title
            let date = stringForMediumDate(timestamp: Int32(item.entry.savedAt), strings: item.presentationData.strings, dateTimeFormat: item.presentationData.dateTimeFormat)
            let preview = item.entry.maskedText.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)

            let (titleLayout, titleApply) = makeTitleLayout(TextNodeLayoutArguments(attributedString: NSAttributedString(string: title, font: Font.semibold(baseSize), textColor: theme.list.itemPrimaryTextColor), maximumNumberOfLines: 1, truncationType: .end, constrainedSize: CGSize(width: textWidth - unreadWidth, height: .greatestFiniteMagnitude)))
            let (dateLayout, dateApply) = makeDateLayout(TextNodeLayoutArguments(attributedString: NSAttributedString(string: date, font: Font.regular(floor(baseSize * 13.0 / 17.0)), textColor: theme.list.itemSecondaryTextColor), maximumNumberOfLines: 1, truncationType: .end, constrainedSize: CGSize(width: textWidth, height: .greatestFiniteMagnitude)))
            let (previewLayout, previewApply) = makePreviewLayout(TextNodeLayoutArguments(attributedString: NSAttributedString(string: preview, font: Font.regular(floor(baseSize * 15.0 / 17.0)), textColor: theme.list.itemPrimaryTextColor), maximumNumberOfLines: 3, truncationType: .end, constrainedSize: CGSize(width: textWidth, height: .greatestFiniteMagnitude), lineSpacing: 0.1))

            let verticalInset: CGFloat = 12.0
            let headerHeight = max(avatarSize, titleLayout.size.height + 2.0 + dateLayout.size.height)
            let contentHeight = verticalInset + headerHeight + 6.0 + previewLayout.size.height + verticalInset
            let insets = itemListNeighborsGroupedInsets(neighbors, params)
            let contentSize = CGSize(width: params.width, height: contentHeight)
            let layout = ListViewItemNodeLayout(contentSize: contentSize, insets: insets)
            let separatorHeight = UIScreenPixel

            return (layout, { [weak self] synchronousLoad, animated in
                guard let self else {
                    return
                }
                self.item = item
                self.layoutParams = params

                self.accessibilityLabel = "\(title), \(date)"
                self.accessibilityValue = preview

                if let updatedTheme {
                    self.topStripeNode.backgroundColor = updatedTheme.list.itemBlocksSeparatorColor
                    self.bottomStripeNode.backgroundColor = updatedTheme.list.itemBlocksSeparatorColor
                    self.backgroundNode.backgroundColor = updatedTheme.list.itemBlocksBackgroundColor
                    self.highlightedBackgroundNode.backgroundColor = updatedTheme.list.itemHighlightedBackgroundColor
                    self.unreadNode.image = generateFilledCircleImage(diameter: 8.0, color: updatedTheme.list.itemAccentColor)
                }

                let _ = titleApply()
                let _ = dateApply()
                let _ = previewApply()

                if self.backgroundNode.supernode == nil {
                    self.insertSubnode(self.backgroundNode, at: 0)
                }
                if self.topStripeNode.supernode == nil {
                    self.insertSubnode(self.topStripeNode, at: 1)
                }
                if self.bottomStripeNode.supernode == nil {
                    self.insertSubnode(self.bottomStripeNode, at: 2)
                }
                if self.maskNode.supernode == nil {
                    self.addSubnode(self.maskNode)
                }

                let hasCorners = itemListHasRoundedBlockLayout(params)
                var hasTopCorners = false
                var hasBottomCorners = false
                let topStripeIsHidden: Bool
                switch neighbors.top {
                case .sameSection(false):
                    topStripeIsHidden = true
                default:
                    hasTopCorners = true
                    topStripeIsHidden = hasCorners
                }
                let bottomStripeInset: CGFloat
                let bottomStripeIsHidden: Bool
                switch neighbors.bottom {
                case .sameSection(false):
                    bottomStripeInset = leftInset
                    bottomStripeIsHidden = false
                default:
                    bottomStripeInset = 0.0
                    hasBottomCorners = true
                    bottomStripeIsHidden = hasCorners
                }
                self.updateRevealOptionsSeparatorNodes(top: self.topStripeNode, bottom: self.bottomStripeNode, topIsHidden: topStripeIsHidden, bottomIsHidden: bottomStripeIsHidden, topHiddenByPreviousRevealOptions: neighbors.topHasActiveRevealOptions, bottomHiddenByNextRevealOptions: neighbors.bottomHasActiveRevealOptions)
                self.maskNode.image = hasCorners ? PresentationResourcesItemList.cornersImage(theme, top: hasTopCorners, bottom: hasBottomCorners, glass: true) : nil

                self.backgroundNode.frame = CGRect(origin: CGPoint(x: 0.0, y: -min(insets.top, separatorHeight)), size: CGSize(width: params.width, height: contentSize.height + min(insets.top, separatorHeight) + min(insets.bottom, separatorHeight)))
                self.maskNode.frame = self.backgroundNode.frame.inset(by: UIEdgeInsets(top: 0.0, left: params.leftInset, bottom: 0.0, right: params.rightInset))
                self.topStripeNode.frame = CGRect(origin: CGPoint(x: 0.0, y: -min(insets.top, separatorHeight)), size: CGSize(width: params.width, height: separatorHeight))
                self.bottomStripeNode.frame = CGRect(origin: CGPoint(x: bottomStripeInset, y: contentSize.height - separatorHeight), size: CGSize(width: params.width - bottomStripeInset - params.rightInset, height: separatorHeight))

                self.layoutContent(item: item, params: params, contentSize: contentSize, titleSize: titleLayout.size, dateSize: dateLayout.size, previewSize: previewLayout.size)

                if let peer = item.peer {
                    self.avatarNode.setPeer(context: item.context, theme: theme, peer: peer, synchronousLoad: synchronousLoad)
                } else {
                    self.avatarNode.setCustomLetters([String(item.entry.title.prefix(1))])
                }
                self.unreadNode.isHidden = item.entry.isRead

                self.updateRevealOptionsHighlightedBackgroundFrame(self.highlightedBackgroundNode, frame: CGRect(origin: CGPoint(x: 0.0, y: -UIScreenPixel), size: CGSize(width: params.width, height: contentSize.height + UIScreenPixel + UIScreenPixel)), transition: .immediate, aboveNodes: [self.bottomStripeNode, self.topStripeNode, self.backgroundNode])

                self.updateLayout(size: contentSize, leftInset: params.leftInset, rightInset: params.rightInset)

                let strings = item.presentationData.strings
                let actions = theme.list.itemDisclosureActions
                self.setRevealOptions((left: [], right: [
                    ItemListRevealOption(key: 0, title: item.entry.isRead ? strings.ReadLater_MarkAsUnread : strings.ReadLater_MarkAsRead, icon: .none, color: actions.accent.fillColor, iconColor: actions.accent.foregroundColor, textColor: actions.accent.foregroundColor),
                    ItemListRevealOption(key: 1, title: strings.Common_Delete, icon: .none, color: actions.destructive.fillColor, iconColor: actions.destructive.foregroundColor, textColor: actions.destructive.foregroundColor, isDestructive: true)
                ]))
            })
        }
    }

    private func layoutContent(item: ReadLaterListItem, params: ListViewItemLayoutParams, contentSize: CGSize, titleSize: CGSize, dateSize: CGSize, previewSize: CGSize) {
        let offset = self.revealOffset
        let left = params.leftInset + 16.0 + offset
        let textLeft = left + avatarSize + 12.0
        self.avatarNode.frame = CGRect(origin: CGPoint(x: left, y: 12.0), size: CGSize(width: avatarSize, height: avatarSize))
        let headerHeight = max(avatarSize, titleSize.height + 2.0 + dateSize.height)
        let titleY = 12.0 + floor((headerHeight - titleSize.height - 2.0 - dateSize.height) / 2.0)
        self.titleNode.frame = CGRect(origin: CGPoint(x: textLeft, y: titleY), size: titleSize)
        self.dateNode.frame = CGRect(origin: CGPoint(x: textLeft, y: titleY + titleSize.height + 2.0), size: dateSize)
        self.unreadNode.frame = CGRect(origin: CGPoint(x: params.width - params.rightInset - 16.0 - 8.0 + offset, y: titleY + floor((titleSize.height - 8.0) / 2.0)), size: CGSize(width: 8.0, height: 8.0))
        self.previewNode.frame = CGRect(origin: CGPoint(x: textLeft, y: 12.0 + headerHeight + 6.0), size: previewSize)
    }

    override func setHighlighted(_ highlighted: Bool, at point: CGPoint, animated: Bool) {
        super.setHighlighted(highlighted, at: point, animated: animated)
        self.isHighlighted = highlighted
        self.updateRevealOptionsHighlightedBackgroundNode(self.highlightedBackgroundNode, isHighlighted: highlighted, transition: (animated && !highlighted) ? .animated(duration: 0.3, curve: .easeInOut) : .immediate, aboveNodes: [self.bottomStripeNode, self.topStripeNode, self.backgroundNode])
    }

    override func updateRevealOffset(offset: CGFloat, transition: ContainedViewLayoutTransition) {
        super.updateRevealOffset(offset: offset, transition: transition)
        guard let item = self.item, let params = self.layoutParams else {
            return
        }
        transition.updateFrame(node: self, frame: self.frame)
        self.layoutContent(item: item, params: params, contentSize: self.bounds.size, titleSize: self.titleNode.bounds.size, dateSize: self.dateNode.bounds.size, previewSize: self.previewNode.bounds.size)
    }

    override func revealOptionsActiveStateUpdated(isActive: Bool, transition: ContainedViewLayoutTransition) {
        super.revealOptionsActiveStateUpdated(isActive: isActive, transition: transition)
        self.updateRevealOptionsHighlightedBackgroundNode(self.highlightedBackgroundNode, isHighlighted: self.isHighlighted, transition: transition, aboveNodes: [self.bottomStripeNode, self.topStripeNode, self.backgroundNode])
    }

    override func revealOptionSelected(_ option: ItemListRevealOption, animated: Bool) {
        self.setRevealOptionsOpened(false, animated: true)
        self.revealOptionsInteractivelyClosed()
        guard let item = self.item else {
            return
        }
        if option.key == 0 {
            item.toggleRead()
        } else {
            item.remove()
        }
    }

    override func animateInsertion(_ currentTimestamp: Double, duration: Double, options: ListViewItemAnimationOptions) {
        self.layer.animateAlpha(from: 0.0, to: 1.0, duration: 0.4)
    }

    override func animateRemoved(_ currentTimestamp: Double, duration: Double) {
        self.layer.animateAlpha(from: 1.0, to: 0.0, duration: 0.15, removeOnCompletion: false)
    }
}
