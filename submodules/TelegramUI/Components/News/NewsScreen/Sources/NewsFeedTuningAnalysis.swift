import Foundation
import UIKit
import Display
import SwiftSignalKit

/// The tuning panel "thinking" over the new mix after Apply (FeedPrototype's `NewsFeedAnalysisView`): the rows' icons fly
/// out of their rows as bubbles (glass from iOS 26, one `UIGlassContainerEffect` so they merge) into a ring turning
/// around the News tab's icon, and light up in turn, a selection tick each, over a shimmering "Preparing your feed…";
/// `converge()` pulls them into the center, where they merge into a drop that turns blue, and `finish()` swells it and
/// draws a checkmark on it, "Your feed is ready". The wave over the screen starts from `checkmarkView`.
final class NewsFeedTuningAnalysisView: UIView {
    struct Colors {
        let accent: UIColor
        /// The rows' icons' colour, which a bubble takes off in.
        let icon: UIColor
        /// A bubble's glyph on its way and on the ring.
        let glyph: UIColor
        let ring: UIColor
        let caption: UIColor
        let captionDone: UIColor
        /// A bubble's disc below iOS 26 (no glass).
        let bubbleFill: UIColor
    }

    enum Icon {
        case symbol(UIImage?)
        case emoji(String)
    }

    private enum Metrics {
        static let maxRingDiameter: CGFloat = 240.0
        static let maxBubble: CGFloat = 48.0
        static let minBubble: CGFloat = 30.0
        /// The disc a bubble grows from, about the size of the rows' icons.
        static let bubbleStart: CGFloat = 28.0
        /// A lit bubble's swell, over its size.
        static let pulseGrowth: CGFloat = 8.0
        /// The merged drop, then the checkmark's disc.
        static let merged: CGFloat = 44.0
        static let checkmark: CGFloat = 96.0
        static let captionGap: CGFloat = 16.0
        static let captionHeight: CGFloat = 24.0
        static let feedIcon: CGFloat = 56.0
        /// One turn of the ring.
        static let period: CFTimeInterval = 9.0
    }

    private final class Bubble {
        /// Glass on iOS 26 (positioned by the orbit, sized for the growth and the pulse: no transforms on glass), a
        /// plain disc before.
        let view: UIView
        let contentView: UIView
        /// The glyph in the rows' colour as it leaves its row, the ring's colour, and the accent while lit: copies
        /// crossfaded, as a glyph's `tintColor` does not animate.
        let restIcon = UIImageView()
        let icon = UIImageView()
        let litIcon = UIImageView()
        let emoji = UILabel()
        let isEmoji: Bool

        var glyphs: [UIView] {
            return self.isEmoji ? [self.emoji] : [self.restIcon, self.icon, self.litIcon]
        }

        init(view: UIView, contentView: UIView, isEmoji: Bool) {
            self.view = view
            self.contentView = contentView
            self.isEmoji = isEmoji
        }
    }

    private let colors: Colors
    private let ring = CAShapeLayer()
    private let glassContainer: UIView
    private var bubbles: [Bubble] = []
    private let feedIcon = UIImageView()
    /// The blue drop the merged bubbles turn into, a plain disc over the glass (a glass tint is rebuilt on every
    /// change and does not animate), which swells and carries the checkmark.
    private let drop = UIView()
    private let checkmark = CAShapeLayer()
    private let caption = UILabel()
    private let shimmer = CAGradientLayer()
    private var isConverging = false

    /// The ring turns by placing the bubbles every frame rather than by a layer rotation: glass under a turning
    /// ancestor turns its highlights with it, and the bubbles must leave the ring from where they are.
    private var orbitLink: CADisplayLink?
    private var orbitBegin: CFTimeInterval = 0.0
    private var pulseTimer: Foundation.Timer?
    private var pulseIndex = 0
    private let selection = UISelectionFeedbackGenerator()
    private let success = UINotificationFeedbackGenerator()

    private var ringDiameter: CGFloat = Metrics.maxRingDiameter
    private var bubbleSize: CGFloat = Metrics.maxBubble
    private var ringCenter = CGPoint()

    /// Where the wave starts: the drop that becomes the checkmark.
    var checkmarkView: UIView {
        return self.drop
    }

    init(icons: [Icon], feedIcon: UIImage?, colors: Colors) {
        self.colors = colors
        if #available(iOS 26.0, *) {
            self.glassContainer = UIVisualEffectView(effect: UIGlassContainerEffect())
        } else {
            self.glassContainer = UIView()
        }
        super.init(frame: CGRect())
        self.isUserInteractionEnabled = false

        self.ring.fillColor = nil
        self.ring.strokeColor = colors.ring.cgColor
        self.ring.lineWidth = 1.5
        self.ring.strokeEnd = 0.0
        self.layer.addSublayer(self.ring)

        self.feedIcon.image = feedIcon?.withRenderingMode(.alwaysTemplate)
        self.feedIcon.tintColor = colors.accent
        self.feedIcon.contentMode = .scaleAspectFit
        self.feedIcon.alpha = 0.0
        self.addSubview(self.feedIcon)

        self.addSubview(self.glassContainer)
        let containerContent = (self.glassContainer as? UIVisualEffectView)?.contentView ?? self.glassContainer
        for icon in icons {
            let bubble: Bubble
            if #available(iOS 26.0, *) {
                let glass = UIVisualEffectView(effect: nil)
                glass.cornerConfiguration = .capsule()
                bubble = Bubble(view: glass, contentView: glass.contentView, isEmoji: { if case .emoji = icon { return true } else { return false } }())
            } else {
                let disc = UIView()
                disc.backgroundColor = colors.bubbleFill
                disc.alpha = 0.0
                bubble = Bubble(view: disc, contentView: disc, isEmoji: { if case .emoji = icon { return true } else { return false } }())
            }
            switch icon {
            case let .symbol(image):
                bubble.restIcon.image = image?.withTintColor(colors.icon, renderingMode: .alwaysOriginal)
                bubble.icon.image = image?.withTintColor(colors.glyph, renderingMode: .alwaysOriginal)
                bubble.litIcon.image = image?.withTintColor(colors.accent, renderingMode: .alwaysOriginal)
                bubble.icon.alpha = 0.0
                bubble.litIcon.alpha = 0.0
            case let .emoji(emoji):
                bubble.emoji.text = emoji
                bubble.emoji.font = Font.regular(19.0)
                bubble.emoji.textAlignment = .center
            }
            for glyph in bubble.glyphs {
                if let imageView = glyph as? UIImageView {
                    imageView.contentMode = .center
                }
                // Stays centred while the bubble grows and swells.
                glyph.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin]
                bubble.contentView.addSubview(glyph)
            }
            containerContent.addSubview(bubble.view)
            self.bubbles.append(bubble)
        }

        self.drop.backgroundColor = colors.accent
        self.drop.alpha = 0.0
        self.drop.isUserInteractionEnabled = false
        self.drop.layer.addSublayer(self.checkmark)
        self.checkmark.fillColor = nil
        self.checkmark.strokeColor = UIColor.white.cgColor
        self.checkmark.lineWidth = 7.0
        self.checkmark.lineCap = .round
        self.checkmark.lineJoin = .round
        self.checkmark.strokeEnd = 0.0
        self.addSubview(self.drop)

        self.caption.text = "Preparing your feed…"
        self.caption.font = Font.medium(17.0)
        self.caption.textColor = colors.caption
        self.caption.textAlignment = .center
        self.caption.alpha = 0.0
        self.addSubview(self.caption)
        // A brighter band sweeping across the caption, as a "thinking" text.
        self.shimmer.startPoint = CGPoint(x: 0.0, y: 0.5)
        self.shimmer.endPoint = CGPoint(x: 1.0, y: 0.5)
        self.shimmer.colors = [UIColor(white: 0.0, alpha: 0.45), UIColor.black, UIColor(white: 0.0, alpha: 0.45)].map(\.cgColor)
        self.shimmer.locations = [-0.3, -0.15, 0.0]
        self.caption.layer.mask = self.shimmer
    }

    required init?(coder: NSCoder) {
        preconditionFailure()
    }

    deinit {
        self.orbitLink?.invalidate()
        self.pulseTimer?.invalidate()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if self.window == nil {
            self.stopTimers()
        }
    }

    private func stopTimers() {
        self.orbitLink?.invalidate()
        self.orbitLink = nil
        self.pulseTimer?.invalidate()
        self.pulseTimer = nil
    }

    /// Sizes the ring to the panel: as wide as it leaves room for, with the caption below; the bubbles shrink to share
    /// the ring when there are many.
    override func layoutSubviews() {
        super.layoutSubviews()
        let size = self.bounds.size
        let captionSpace = Metrics.captionGap + Metrics.captionHeight
        var diameter = min(Metrics.maxRingDiameter, size.width - 40.0 - Metrics.maxBubble, size.height - 32.0 - Metrics.maxBubble - captionSpace)
        diameter = max(100.0, diameter)
        let count = CGFloat(max(1, self.bubbles.count))
        let bubble = max(Metrics.minBubble, min(Metrics.maxBubble, floor(CGFloat.pi * diameter / count * 0.78)))
        self.ringDiameter = diameter
        self.bubbleSize = bubble
        let blockHeight = diameter + bubble + captionSpace
        let top = floor((size.height - blockHeight) / 2.0)
        self.ringCenter = CGPoint(x: floor(size.width / 2.0), y: top + (diameter + bubble) / 2.0)

        self.glassContainer.frame = self.bounds
        self.ring.bounds = CGRect(origin: CGPoint(), size: CGSize(width: diameter, height: diameter))
        self.ring.position = self.ringCenter
        self.ring.path = UIBezierPath(ovalIn: self.ring.bounds).cgPath
        self.feedIcon.bounds = CGRect(origin: CGPoint(), size: CGSize(width: Metrics.feedIcon, height: Metrics.feedIcon))
        self.feedIcon.center = self.ringCenter
        self.caption.frame = CGRect(x: 16.0, y: self.ringCenter.y + (diameter + bubble) / 2.0 + Metrics.captionGap, width: size.width - 32.0, height: Metrics.captionHeight)
        self.shimmer.frame = self.caption.bounds
        if !self.isConverging {
            self.drop.bounds = CGRect(origin: CGPoint(), size: CGSize(width: Metrics.merged, height: Metrics.merged))
            self.drop.layer.cornerRadius = Metrics.merged / 2.0
            self.drop.center = self.ringCenter
        }
    }

    /// Bubble `index` on the ring turned by `turn`: clockwise from the top.
    private func orbitPoint(_ index: Int, turn: CGFloat) -> CGPoint {
        let radius = self.ringDiameter / 2.0
        let angle = -CGFloat.pi / 2.0 + CGFloat(index) * 2.0 * .pi / CGFloat(max(1, self.bubbles.count)) + turn
        return CGPoint(x: self.ringCenter.x + radius * cos(angle), y: self.ringCenter.y + radius * sin(angle))
    }

    private func setBubbleSize(_ bubble: Bubble, _ size: CGFloat) {
        bubble.view.bounds = CGRect(origin: CGPoint(), size: CGSize(width: size, height: size))
        if bubble.view is UIVisualEffectView {
            return
        }
        bubble.view.layer.cornerRadius = size / 2.0
    }

    /// `sources`: the rows' icon centres in this view.
    func start(from sources: [CGPoint], reduceMotion: Bool) {
        self.layoutIfNeeded()
        for (index, bubble) in self.bubbles.enumerated() {
            let source = index < sources.count ? sources[index] : self.ringCenter
            bubble.view.center = source
            self.setBubbleSize(bubble, Metrics.bubbleStart)
            for glyph in bubble.glyphs {
                glyph.frame = CGRect(origin: CGPoint(), size: CGSize(width: Metrics.bubbleStart, height: Metrics.bubbleStart))
            }
            bubble.restIcon.alpha = 1.0
            let delay = 0.05 + Double(index) * 0.045
            UIView.animate(withDuration: 0.75, delay: delay, usingSpringWithDamping: 0.78, initialSpringVelocity: 0.0, options: [], animations: {
                bubble.view.center = self.orbitPoint(index, turn: 0.0)
                self.setBubbleSize(bubble, self.bubbleSize)
                if #available(iOS 26.0, *), let glass = bubble.view as? UIVisualEffectView {
                    // Glass materializes through `effect`: a glass view revealed through `alpha` does not render.
                    glass.effect = UIGlassEffect(style: .regular)
                } else {
                    bubble.view.alpha = 1.0
                }
            })
            if !bubble.isEmoji {
                // Takes off in its row's colour and darkens on the way.
                UIView.animate(withDuration: 0.4, delay: delay, options: [.curveEaseInOut], animations: {
                    bubble.icon.alpha = 1.0
                    bubble.restIcon.alpha = 0.0
                })
            }
        }

        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = 0.0
        draw.toValue = 1.0
        draw.duration = 0.8
        draw.beginTime = CACurrentMediaTime() + 0.15
        draw.fillMode = .backwards
        draw.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        self.ring.strokeEnd = 1.0
        self.ring.add(draw, forKey: "draw")

        UIView.animate(withDuration: 0.4, delay: 0.3, options: [], animations: {
            self.feedIcon.alpha = 1.0
            self.caption.alpha = 1.0
        })
        if !reduceMotion {
            let breathe = CABasicAnimation(keyPath: "transform.scale")
            breathe.fromValue = 1.0
            breathe.toValue = 1.1
            breathe.duration = 0.9
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            self.feedIcon.layer.add(breathe, forKey: "breathe")
        }

        let sweep = CABasicAnimation(keyPath: "locations")
        sweep.fromValue = [-0.3, -0.15, 0.0]
        sweep.toValue = [1.0, 1.15, 1.3]
        sweep.duration = 1.4
        sweep.repeatCount = .infinity
        self.shimmer.add(sweep, forKey: "sweep")

        if !reduceMotion {
            // Turns once the bubbles have mostly landed. Setting the centres under the flights' springs does not cut
            // them: UIKit's position animations are additive, so the flights settle onto the moving ring.
            self.orbitBegin = CACurrentMediaTime() + 0.45
            let link = CADisplayLink(target: NewsTuningAnalysisLinkTarget(self), selector: #selector(NewsTuningAnalysisLinkTarget.tick(_:)))
            link.add(to: .main, forMode: .common)
            self.orbitLink = link
        }

        self.selection.prepare()
        let target = NewsTuningAnalysisLinkTarget(self)
        Queue.mainQueue().after(0.75, { [weak self] in
            guard let self, !self.isConverging, self.window != nil else {
                return
            }
            let timer = Foundation.Timer(timeInterval: 0.32, target: target, selector: #selector(NewsTuningAnalysisLinkTarget.pulseTick), userInfo: nil, repeats: true)
            RunLoop.main.add(timer, forMode: .common)
            self.pulseTimer = timer
            self.pulseNext()
        })
    }

    fileprivate func orbitTick() {
        guard !self.isConverging else {
            return
        }
        let elapsed = max(0.0, CACurrentMediaTime() - self.orbitBegin)
        let turn = CGFloat(elapsed / Metrics.period) * 2.0 * .pi
        for index in self.bubbles.indices {
            self.bubbles[index].view.center = self.orbitPoint(index, turn: turn)
        }
    }

    fileprivate func pulseNext() {
        guard !self.isConverging, !self.bubbles.isEmpty else {
            return
        }
        let bubble = self.bubbles[self.pulseIndex % self.bubbles.count]
        self.pulseIndex += 1
        self.selection.selectionChanged()
        let base = self.bubbleSize
        UIView.animate(withDuration: 0.16, delay: 0.0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
            self.setBubbleSize(bubble, base + Metrics.pulseGrowth)
            bubble.litIcon.alpha = 1.0
        }, completion: { _ in
            guard !self.isConverging else {
                return
            }
            UIView.animate(withDuration: 0.45, delay: 0.0, usingSpringWithDamping: 0.6, initialSpringVelocity: 0.0, options: [.beginFromCurrentState], animations: {
                self.setBubbleSize(bubble, base)
            })
            // Fades back without the spring's overshoot.
            UIView.animate(withDuration: 0.35, delay: 0.0, options: [.curveEaseInOut], animations: {
                bubble.litIcon.alpha = 0.0
            })
        })
    }

    /// The bubbles leave the ring for its centre, where they merge into one drop that turns blue; the ring and the
    /// feed's icon go in with them. 0.6 s before `finish()`.
    func converge() {
        self.isConverging = true
        self.stopTimers()
        self.success.prepare()
        if #available(iOS 26.0, *), let container = self.glassContainer as? UIVisualEffectView {
            // Merge from farther apart, so the bubbles join on their way in instead of popping together at the end.
            let effect = UIGlassContainerEffect()
            effect.spacing = 24.0
            container.effect = effect
        }
        let center = self.ringCenter
        for (index, bubble) in self.bubbles.enumerated() {
            UIView.animate(withDuration: 0.15, delay: 0.0, options: [.beginFromCurrentState], animations: {
                for glyph in bubble.glyphs {
                    glyph.alpha = 0.0
                }
            })
            UIView.animate(withDuration: 0.5, delay: Double(index) * 0.02, usingSpringWithDamping: 0.82, initialSpringVelocity: 0.0, options: [.beginFromCurrentState], animations: {
                bubble.view.center = center
                self.setBubbleSize(bubble, Metrics.merged)
            })
        }
        self.feedIcon.layer.removeAnimation(forKey: "breathe")
        UIView.animate(withDuration: 0.3, delay: 0.0, options: [.curveEaseIn], animations: {
            self.feedIcon.alpha = 0.0
            self.feedIcon.transform = CGAffineTransform(scaleX: 0.5, y: 0.5)
        })
        let shrink = CABasicAnimation(keyPath: "transform.scale")
        shrink.fromValue = 1.0
        shrink.toValue = 0.2
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1.0
        fade.toValue = 0.0
        let group = CAAnimationGroup()
        group.animations = [shrink, fade]
        group.duration = 0.35
        group.timingFunction = CAMediaTimingFunction(name: .easeIn)
        self.ring.opacity = 0.0
        self.ring.transform = CATransform3DMakeScale(0.2, 0.2, 1.0)
        self.ring.add(group, forKey: "converge")

        // Turns blue once they have stuck together.
        self.drop.center = center
        UIView.animate(withDuration: 0.3, delay: 0.3, options: [.curveEaseInOut], animations: {
            self.drop.alpha = 0.92
        })
    }

    /// The blue drop swells, a checkmark is drawn on it, and the caption says the feed is ready.
    func finish() {
        self.success.notificationOccurred(.success)
        let size = Metrics.checkmark
        let fromSize = self.drop.layer.presentation()?.bounds.width ?? self.drop.bounds.width
        let fromAlpha = CGFloat(self.drop.layer.presentation()?.opacity ?? Float(self.drop.alpha))
        self.drop.layer.removeAllAnimations()
        self.drop.alpha = 0.92
        self.drop.layer.animateAlpha(from: fromAlpha, to: 0.92, duration: 0.2)
        // Swells with a little overshoot (below the critical damping of 60 at the default stiffness), its rounding
        // with it, so it stays a disc.
        self.drop.bounds = CGRect(origin: CGPoint(), size: CGSize(width: size, height: size))
        self.drop.layer.cornerRadius = size / 2.0
        self.drop.layer.animateSpring(from: NSValue(cgRect: CGRect(origin: CGPoint(), size: CGSize(width: fromSize, height: fromSize))), to: NSValue(cgRect: self.drop.bounds), keyPath: "bounds", duration: 0.6, damping: 38.0)
        self.drop.layer.animateSpring(from: (fromSize / 2.0) as NSNumber, to: (size / 2.0) as NSNumber, keyPath: "cornerRadius", duration: 0.6, damping: 38.0)
        for bubble in self.bubbles {
            // Hidden under the swelling drop.
            UIView.animate(withDuration: 0.2, animations: {
                if #available(iOS 26.0, *), let glass = bubble.view as? UIVisualEffectView {
                    glass.effect = nil
                } else {
                    bubble.view.alpha = 0.0
                }
            })
        }

        let path = UIBezierPath()
        path.move(to: CGPoint(x: size * 0.29, y: size * 0.52))
        path.addLine(to: CGPoint(x: size * 0.44, y: size * 0.66))
        path.addLine(to: CGPoint(x: size * 0.72, y: size * 0.37))
        self.checkmark.frame = CGRect(origin: CGPoint(), size: CGSize(width: size, height: size))
        self.checkmark.path = path.cgPath
        self.checkmark.strokeEnd = 1.0
        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = 0.0
        draw.toValue = 1.0
        draw.duration = 0.35
        draw.beginTime = CACurrentMediaTime() + 0.12
        draw.fillMode = .backwards
        draw.timingFunction = CAMediaTimingFunction(name: .easeOut)
        self.checkmark.add(draw, forKey: "draw")

        self.shimmer.removeAllAnimations()
        self.caption.layer.mask = nil
        UIView.transition(with: self.caption, duration: 0.25, options: .transitionCrossDissolve, animations: {
            self.caption.text = "Your feed is ready"
            self.caption.textColor = self.colors.captionDone
        })
    }
}

/// Holds the analysis weakly: a display link and a timer retain their targets.
private final class NewsTuningAnalysisLinkTarget: NSObject {
    private weak var view: NewsFeedTuningAnalysisView?

    init(_ view: NewsFeedTuningAnalysisView) {
        self.view = view
    }

    @objc func tick(_ link: CADisplayLink) {
        guard let view = self.view else {
            link.invalidate()
            return
        }
        view.orbitTick()
    }

    @objc func pulseTick(_ timer: Foundation.Timer) {
        guard let view = self.view else {
            timer.invalidate()
            return
        }
        view.pulseNext()
    }
}
