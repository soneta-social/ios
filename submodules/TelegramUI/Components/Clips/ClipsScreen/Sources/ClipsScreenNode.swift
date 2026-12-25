// Adapted from datasub-token/telegram-clips (b1668ce), GPL-2.0.
import AccountContext
import AsyncDisplayKit
import ComponentFlow
import Display
import Foundation
import GlassBackgroundComponent
import NewsFeedComponents
import NewsFeedSupport
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import UIKit

/// For you | Added at the top, as the News tab's switch: one glass capsule, a lens under the chosen title.
private final class ClipsSegmentsView: UIView {
    private let glass = GlassBackgroundView()
    private let lens = UIView()
    private let labels: [UILabel] = [UILabel(), UILabel()]
    private(set) var selected = 0
    var onSelect: ((Int) -> Void)?

    init(titles: [String]) {
        super.init(frame: CGRect())
        self.addSubview(self.glass)
        self.lens.backgroundColor = UIColor(white: 1.0, alpha: 0.16)
        self.glass.contentView.addSubview(self.lens)
        for (i, label) in self.labels.enumerated() {
            label.text = titles[i]
            label.font = Font.semibold(15.0)
            label.textAlignment = .center
            label.isUserInteractionEnabled = true
            label.tag = i
            label.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(self.tapped(_:))))
            self.glass.contentView.addSubview(label)
        }
        self.updateColors()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        guard let index = recognizer.view?.tag, index != self.selected else {
            return
        }
        self.setSelected(index, animated: true)
        self.onSelect?(index)
    }

    func setSelected(_ index: Int, animated: Bool) {
        self.selected = index
        if animated {
            UIView.animate(withDuration: 0.4, delay: 0.0, usingSpringWithDamping: 1.0, initialSpringVelocity: 0.0, options: [.beginFromCurrentState], animations: {
                self.layoutLens()
                self.updateColors()
            }, completion: nil)
        } else {
            self.layoutLens()
            self.updateColors()
        }
    }

    private func updateColors() {
        for (i, label) in self.labels.enumerated() {
            label.textColor = i == self.selected ? .white : UIColor(white: 1.0, alpha: 0.62)
        }
    }

    private func layoutLens() {
        let half = (self.bounds.width - 8.0) / 2.0
        self.lens.frame = CGRect(x: 4.0 + CGFloat(self.selected) * half, y: 4.0, width: half, height: self.bounds.height - 8.0)
        self.lens.layer.cornerRadius = (self.bounds.height - 8.0) / 2.0
    }

    func update(size: CGSize) {
        self.glass.frame = CGRect(origin: CGPoint(), size: size)
        self.glass.update(size: size, cornerRadius: size.height / 2.0, isDark: true, tintColor: .init(kind: .panel), transition: .immediate)
        let half = (size.width - 8.0) / 2.0
        for (i, label) in self.labels.enumerated() {
            label.frame = CGRect(x: 4.0 + CGFloat(i) * half, y: 4.0, width: half, height: size.height - 8.0)
        }
        self.layoutLens()
    }
}

/// The Clips tab's content: a vertical pager of clips, one to a screen, the one on screen playing with sound and the
/// ones next to it ready; For you | Added over it.
final class ClipsScreenNode: ASDisplayNode, UIScrollViewDelegate {
    private let context: AccountContext
    private var presentationData: PresentationData

    private var pager: UIScrollView?
    private var segments: ClipsSegmentsView?
    private let feedSource: EngineFeedSource
    private let spinner = UIActivityIndicatorView(style: .large)
    private let refreshController = NewsRefreshController()
    private var refreshHold: CGFloat = 0
    private var refreshGeneration = 0
    private let refreshDrop = NewsRefreshDrop()
    private let dropHost = UIView()
    private var emptyLabel: UILabel?
    private var feeds: [Int: ClipsFeed] = [:]
    private var selectedFeed = 0
    private var items: [ClipItem] = []
    private var pages: [EngineMessage.Id: ClipPageView] = [:]
    private var currentIndex = 0
    private var validLayout: ContainerViewLayout?
    private var isActive = false

    var openComments: ((ClipItem) -> Void)?
    var share: ((ClipItem) -> Void)?
    var openMenu: ((ClipItem, UIView) -> Void)?
    var openChannel: ((ClipItem) -> Void)?

    init(context: AccountContext, feedSource: EngineFeedSource) {
        self.feedSource = feedSource
        self.context = context
        self.presentationData = context.sharedContext.currentPresentationData.with { $0 }
        super.init()
        self.backgroundColor = .black
    }

    override func didLoad() {
        super.didLoad()

        let pager = UIScrollView()
        pager.isPagingEnabled = true
        pager.showsVerticalScrollIndicator = false
        pager.contentInsetAdjustmentBehavior = .never
        pager.alwaysBounceVertical = true
        pager.decelerationRate = .fast
        pager.delegate = self
        self.view.addSubview(pager)
        self.pager = pager
        self.spinner.color = .white
        self.view.addSubview(self.spinner)

        let emptyLabel = UILabel()
        emptyLabel.font = Font.regular(15.0)
        emptyLabel.textColor = UIColor(white: 1.0, alpha: 0.6)
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        emptyLabel.isHidden = true
        self.view.addSubview(emptyLabel)
        self.emptyLabel = emptyLabel

        let strings = self.presentationData.strings
        let segments = ClipsSegmentsView(titles: [strings.News_Segment_ForYou, strings.News_Segment_Added])
        segments.onSelect = { [weak self] index in
            self?.selectFeed(index)
        }
        self.dropHost.isUserInteractionEnabled = false
        self.dropHost.addSubview(self.refreshDrop.glassView)
        self.view.addSubview(self.dropHost)
        self.view.addSubview(segments)
        self.segments = segments

        self.refreshController.selectedPage = { [weak self] in self?.selectedFeed ?? 0 }
        self.refreshController.makeInput = { [weak self] page in
            guard let self, let pager = self.pager, let island = self.segments?.frame else { return nil }
            let gap = max(self.refreshHold, -pager.contentOffset.y)
            return NewsRefreshInput(
                gap: gap, isDragging: pager.isDragging,
                atEdge: abs(pager.contentOffset.y) < 1.5,
                canPull: self.isActive && page == self.selectedFeed && self.currentIndex == 0,
                islandFrame: island, restingSearchFieldTop: island.maxY + 8, firstPostTop: nil
            )
        }
        self.refreshController.onBegin = { [weak self] page in
            guard let self else { return }
            self.refreshGeneration += 1
            let generation = self.refreshGeneration
            self.feeds[page]?.refresh()
            // Bound the animation independently of the feed's network request.
            DispatchQueue.main.asyncAfter(deadline: .now() + NewsReloadTracker.timeout) { [weak self] in
                guard let self, self.refreshGeneration == generation, self.refreshController.refreshPage == page else { return }
                self.refreshController.fetchEnded(.nothing)
            }
        }
        self.refreshController.onHold = { [weak self] page, hold in
            // Keep the drop extended without displacing the full-screen video.
            guard let self, self.selectedFeed == page else { return }
            self.refreshHold = hold
        }
        self.refreshController.onPose = { [weak self] _, pose in
            guard let self else { return }
            self.spinner.isHidden = !self.spinner.isAnimating || pose.isVisible
            self.refreshDrop.update(pose: pose, islandSize: self.dropHost.bounds.size, theme: self.presentationData.theme)
        }
    }

    func scrollToTop() {
        guard let pager = self.pager, self.currentIndex != 0 || pager.contentOffset.y > 0 else { return }
        // Only adjacent pages exist. Crossfade the old frame for a long jump.
        let snapshot = self.currentIndex > 1 ? pager.snapshotView(afterScreenUpdates: false) : nil
        if let snapshot {
            snapshot.frame = pager.frame
            snapshot.isUserInteractionEnabled = false
            self.view.insertSubview(snapshot, aboveSubview: pager)
            snapshot.layer.animateAlpha(from: 1, to: 0, duration: 0.22, removeOnCompletion: false, completion: { [weak snapshot] _ in
                snapshot?.removeFromSuperview()
            })
        }
        let animate = self.currentIndex == 1 && !self.presentationData.reduceMotion
        pager.setContentOffset(.zero, animated: animate)
        if !animate {
            self.pageSettled(pager)
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        self.refreshController.listMoved()
    }

    func updatePresentationData(_ presentationData: PresentationData) {
        self.presentationData = presentationData
    }

    private func feed(_ index: Int) -> ClipsFeed {
        if let feed = self.feeds[index] {
            return feed
        }
        let feed = ClipsFeed(context: self.context, source: self.feedSource, forYou: index == 0)
        feed.updated = { [weak self, weak feed] reset in
            guard let self, let feed, self.feeds[self.selectedFeed] === feed else {
                return
            }
            self.setItems(feed.items, isLoading: feed.isLoading, reset: reset && self.currentIndex == 0)
        }
        self.feeds[index] = feed
        return feed
    }

    /// For you → Added: the clips change through a fade, the new feed starts at its first clip.
    private func selectFeed(_ index: Int) {
        self.refreshController.detach()
        self.refreshHold = 0
        self.selectedFeed = index
        let feed = self.feed(index)
        if let pager = self.pager, !self.items.isEmpty {
            let snapshot = pager.snapshotView(afterScreenUpdates: false)
            if let snapshot {
                snapshot.frame = pager.frame
                self.view.insertSubview(snapshot, aboveSubview: pager)
                snapshot.layer.animateAlpha(from: 1.0, to: 0.0, duration: 0.3, removeOnCompletion: false, completion: { [weak snapshot] _ in
                    snapshot?.removeFromSuperview()
                })
            }
        }
        self.setItems(feed.items, isLoading: feed.isLoading, reset: true)
    }

    private func setItems(_ items: [ClipItem], isLoading: Bool, reset: Bool = false) {
        let currentId = reset ? nil : self.currentItem?.id
        self.items = items
        let ids = Set(items.map(\.id))
        for (id, page) in self.pages where !ids.contains(id) {
            page.setPlayback(.none)
            page.removeFromSuperview()
            self.pages[id] = nil
        }
        if let currentId, let index = items.firstIndex(where: { $0.id == currentId }) {
            self.currentIndex = index
        } else {
            self.currentIndex = 0
            if self.refreshController.isIdle { self.pager?.contentOffset = CGPoint() }
        }
        if !isLoading && self.refreshController.refreshPage == self.selectedFeed {
            self.refreshController.fetchEnded(.nothing)
        }
        if isLoading && items.isEmpty {
            self.spinner.startAnimating()
        } else {
            self.spinner.stopAnimating()
        }
        if let emptyLabel = self.emptyLabel {
            let strings = self.presentationData.strings
            emptyLabel.isHidden = isLoading || !items.isEmpty
            emptyLabel.text = self.feeds[self.selectedFeed]?.hasError == true ? strings.Clips_Error : (self.selectedFeed == 0 ? strings.Clips_Empty : strings.Clips_EmptyAdded)
        }
        if let layout = self.validLayout {
            self.containerLayoutUpdated(layout, transition: .immediate)
        }
    }

    func setActive(_ active: Bool) {
        guard self.isActive != active else { return }
        self.isActive = active
        self.refreshController.isScreenVisible = active
        if active && self.feeds[self.selectedFeed] == nil {
            self.selectFeed(self.selectedFeed)
        }
        self.updatePages()
    }

    var currentItem: ClipItem? {
        return self.currentIndex < self.items.count ? self.items[self.currentIndex] : nil
    }

    /// Not Interested: on to the next clip.
    func skipCurrent() {
        guard let pager = self.pager, self.currentIndex + 1 < self.items.count else {
            return
        }
        pager.setContentOffset(CGPoint(x: 0.0, y: CGFloat(self.currentIndex + 1) * pager.bounds.height), animated: true)
    }

    func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        self.validLayout = layout
        guard let pager = self.pager else {
            return
        }
        let size = layout.size
        pager.frame = CGRect(origin: CGPoint(), size: size)
        pager.contentSize = CGSize(width: size.width, height: size.height * CGFloat(max(self.items.count, 1)))
        let offset = CGPoint(x: 0.0, y: CGFloat(self.currentIndex) * size.height)
        if self.refreshController.isIdle && abs(pager.contentOffset.y - offset.y) > 1.0 && !pager.isDragging && !pager.isDecelerating {
            pager.contentOffset = offset
        }

        let topInset = layout.statusBarHeight ?? 0.0
        let segmentsSize = CGSize(width: 228.0, height: 44.0)
        self.segments?.frame = CGRect(origin: CGPoint(x: floor((size.width - segmentsSize.width) / 2.0), y: topInset + 10.0), size: segmentsSize)
        self.segments?.update(size: segmentsSize)
        self.dropHost.frame = self.segments?.frame ?? .zero
        self.refreshController.listMoved()
        self.spinner.center = CGPoint(x: size.width / 2.0, y: size.height / 2.0)
        self.emptyLabel?.frame = CGRect(x: 32.0, y: floor(size.height / 2.0) - 40.0, width: size.width - 64.0, height: 80.0)
        self.updatePages()
    }

    /// Pages within one of the one on screen exist; it plays, its neighbours are ready, the rest are let go.
    private func updatePages() {
        guard let pager = self.pager, let layout = self.validLayout else {
            return
        }
        let size = layout.size
        let topInset = layout.statusBarHeight ?? 0.0
        let bottomInset = layout.intrinsicInsets.bottom
        let autoplay = self.context.sharedContext.energyUsageSettings.autoplayVideo
        for (index, item) in self.items.enumerated() {
            let distance = abs(index - self.currentIndex)
            if distance > 1 {
                if let page = self.pages[item.id] {
                    page.setPlayback(.none)
                    page.removeFromSuperview()
                    self.pages[item.id] = nil
                }
                continue
            }
            let page: ClipPageView
            if let current = self.pages[item.id], current.item.file.fileId == item.file.fileId {
                page = current
                page.updateReactions(item.message)
            } else {
                if let old = self.pages[item.id] {
                    old.setPlayback(.none)
                    old.removeFromSuperview()
                }
                page = ClipPageView(context: self.context, presentationData: self.presentationData, item: item)
                page.openComments = { [weak self] item in
                    self?.openComments?(item)
                }
                page.share = { [weak self] item in
                    self?.share?(item)
                }
                page.openMenu = { [weak self] item, sourceView in
                    self?.openMenu?(item, sourceView)
                }
                page.openChannel = { [weak self] item in
                    self?.openChannel?(item)
                }
                self.pages[item.id] = page
                pager.addSubview(page)
            }
            page.frame = CGRect(x: 0.0, y: CGFloat(index) * size.height, width: size.width, height: size.height)
            page.update(size: size, topInset: topInset, bottomInset: bottomInset)
            let playback: ClipPageView.Playback
            if !self.isActive {
                playback = .none
            } else if distance == 0 {
                playback = .playing
            } else {
                playback = autoplay ? .prepared : .none
            }
            page.setPlayback(playback, autoplay: autoplay)
        }
    }

    // MARK: UIScrollViewDelegate

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        self.pageSettled(scrollView)
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        self.pageSettled(scrollView)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            self.pageSettled(scrollView)
        }
    }

    private func pageSettled(_ scrollView: UIScrollView) {
        let height = max(scrollView.bounds.height, 1.0)
        let index = ClipPolicy.page(offset: scrollView.contentOffset.y, height: height, count: self.items.count)
        if index != self.currentIndex {
            self.currentIndex = index
            self.updatePages()
        }
        if index + 3 >= self.items.count {
            self.feeds[self.selectedFeed]?.loadMore()
        }
    }
}
