// From FeedPrototype (github.com/IlyaGrshin/FeedPrototype, Packages/PriceChart, commit 535d3c1), GPL-2.0.

import Foundation
import UIKit
import AsyncDisplayKit
import Display

/// A price chart: the candles of one period as a line through their closes over a fading fill, or as
/// candlesticks, with a dashed line at the period's opening price and the period's high and low marked.
///
/// Everything is drawn into a few `CAShapeLayer`s from the current state every frame of a transition, the
/// way Telegram's charts animate (`GraphCore`'s renderers redraw from an animated range): two springs on a
/// display link drive it.
/// - The style (0 = line, 1 = candles): every candle grows out of its point on the line (its close), its
///   body toward its open and its wick toward its high and low, from left to right, while the line and its
///   fill fade; back, they shrink into the line.
/// - New candles (another period, or a live price): the line morphs from its old shape to the new one (both
///   sampled at the union of their points, so it ends exactly on the new line), the price axis follows,
///   candles crossfade.
///
/// A long press or a horizontal drag scrubs: a crosshair and a dot follow the finger — gliding along the line,
/// snapping to candle centers as candles — and each new candle is reported (`scrubbingChanged`) with a selection
/// haptic.
public final class PriceChartNode: ASDisplayNode {
    public var theme: PriceChartTheme {
        didSet {
            self.render()
        }
    }
    /// The high and low labels' text.
    public var formatPrice: (Double) -> String = { String(format: "%.3f", $0) }
    /// The finger moved onto another candle (its index), or let go (nil).
    public var scrubbingChanged: ((Int?) -> Void)?
    /// Room above the highest price and below the lowest one, for their labels.
    public var verticalInset: CGFloat = 22.0
    /// Room right of the last price for its live dot: the line and the candles end there, the dashed
    /// opening line runs on to the edge.
    public var trailingInset: CGFloat = 14.0
    /// Extra room above the plot as candles (for a line of the candle's prices over the chart): the plot
    /// shrinks into it along with the style morph.
    public var candlesTopInset: CGFloat = 0.0
    /// The high and low labels keep this far from the chart's sides (the card's text inset, the chart
    /// itself running edge to edge).
    public var labelSideInset: CGFloat = 2.0
    /// The dot on the last price, pulsing while the price is live.
    public var showsLiveDot = true {
        didSet {
            self.render()
        }
    }

    public private(set) var candles: [PriceCandle] = []
    public private(set) var chartStyle: PriceChartStyle = .line
    public private(set) var scrubIndex: Int?
    /// The finger's x while scrubbing: the line's crosshair follows it, candles snap to their centers.
    private var scrubX: CGFloat?

    private let fillLayer = CAGradientLayer()
    private let fillMaskLayer = CAShapeLayer()
    private let baselineLayer = CAShapeLayer()
    private let lineLayer = CAShapeLayer()
    private let previousUpLayer = CAShapeLayer()
    private let previousDownLayer = CAShapeLayer()
    private let upLayer = CAShapeLayer()
    private let downLayer = CAShapeLayer()
    private let crosshairLayer = CAShapeLayer()
    private let dotLayer = CAShapeLayer()
    /// Clips the line, the fill and the candles to the plot: sliding, they run past its edges.
    private let plotLayer = CALayer()
    /// The plot's mask while scrubbing: opaque up to the finger, `scrubDimmedAlpha` after it (what's later
    /// than the scrubbed candle fades back, as in Stocks).
    private let scrubMaskLayer = CALayer()
    private let scrubMaskLeftLayer = CALayer()
    private let scrubMaskRightLayer = CALayer()
    /// Where the dimmed part starts; kept after the finger lifts, while it fades back in.
    private var scrubDimX: CGFloat?
    private static let scrubDimmedAlpha: Float = 0.25
    private let liveDotLayer = CALayer()
    private let livePulseLayer = CALayer()
    private let labelsNode = ASDisplayNode()
    private let highLabelNode = ImmediateTextNode()
    private let lowLabelNode = ImmediateTextNode()

    /// What's on screen at the start of a data transition.
    private var previous: Snapshot?
    private var line = PricePolyline(u: [], price: [])
    private var range = PriceRange(min: 0.0, max: 1.0)
    private var labels: (high: LabelState, low: LabelState)?

    private var dataSpring = PriceChartSpring(value: 1.0, response: 0.55, dampingRatio: 0.9)
    private var styleSpring = PriceChartSpring(value: 0.0, response: 0.8, dampingRatio: 1.0)
    /// The first appearance: 0 = everything flat on the bottom edge, 1 = drawn.
    private var appearSpring = PriceChartSpring(value: 1.0, response: 1.0, dampingRatio: 1.0)
    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?

    private let selectionFeedback = UISelectionFeedbackGenerator()
    private lazy var gestureDelegate = PriceChartGestureDelegate(node: self)

    private static let lineWidth: CGFloat = 2.0

    public init(theme: PriceChartTheme = PriceChartTheme()) {
        self.theme = theme
        super.init()

        self.labelsNode.isUserInteractionEnabled = false
        for node in [self.highLabelNode, self.lowLabelNode] {
            node.displaysAsynchronously = false
            node.isUserInteractionEnabled = false
            self.labelsNode.addSubnode(node)
        }
        self.addSubnode(self.labelsNode)
    }

    deinit {
        self.displayLink?.invalidate()
    }

    override public func didLoad() {
        super.didLoad()

        self.fillLayer.mask = self.fillMaskLayer
        self.lineLayer.fillColor = nil
        self.lineLayer.lineWidth = PriceChartNode.lineWidth
        self.lineLayer.lineJoin = .round
        self.lineLayer.lineCap = .round
        self.baselineLayer.fillColor = nil
        self.baselineLayer.lineWidth = 1.0
        self.baselineLayer.lineDashPattern = [2.0, 3.0]
        self.crosshairLayer.fillColor = nil
        self.crosshairLayer.lineWidth = 1.0
        self.dotLayer.lineWidth = 2.0
        self.plotLayer.masksToBounds = true
        for layer in [self.scrubMaskLeftLayer, self.scrubMaskRightLayer] {
            layer.backgroundColor = UIColor.black.cgColor
            self.scrubMaskLayer.addSublayer(layer)
        }
        self.plotLayer.mask = self.scrubMaskLayer
        for layer in [self.fillLayer, self.previousUpLayer, self.previousDownLayer, self.upLayer, self.downLayer, self.lineLayer] {
            self.plotLayer.addSublayer(layer)
        }
        for layer in [self.baselineLayer, self.plotLayer, self.livePulseLayer, self.liveDotLayer, self.crosshairLayer, self.dotLayer] {
            self.layer.insertSublayer(layer, below: self.labelsNode.layer)
        }
        // The live dot: 8pt, four times the line's width, with a halo
        // swelling out of it and fading every 1.6 s.
        let dotSize: CGFloat = 8.0
        self.liveDotLayer.bounds = CGRect(x: 0.0, y: 0.0, width: dotSize, height: dotSize)
        self.liveDotLayer.cornerRadius = dotSize / 2.0
        self.liveDotLayer.borderWidth = 0.0
        self.livePulseLayer.bounds = self.liveDotLayer.bounds
        self.livePulseLayer.cornerRadius = dotSize / 2.0
        self.addLivePulse()

        let press = UILongPressGestureRecognizer(target: self, action: #selector(self.scrubGesture(_:)))
        press.minimumPressDuration = 0.15
        press.delegate = self.gestureDelegate
        self.view.addGestureRecognizer(press)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(self.scrubGesture(_:)))
        pan.delegate = self.gestureDelegate
        self.view.addGestureRecognizer(pan)
    }

    override public func layout() {
        super.layout()
        self.render()
    }

    // MARK: Data

    /// Shows `candles`, morphing from what's on screen when `animated`.
    public func setCandles(_ candles: [PriceCandle], animated: Bool) {
        guard candles != self.candles else {
            return
        }
        // A live tick: only the last close moved. At the price's scale that's a fraction of a point, so the
        // live dot swells for a moment to show it arrived.
        if animated, candles.count == self.candles.count, candles.first?.time == self.candles.first?.time, candles.last?.time == self.candles.last?.time, candles.last?.close != self.candles.last?.close {
            self.bumpLiveDot()
        }
        if animated && !self.candles.isEmpty && !candles.isEmpty {
            // Interrupting a transition starts the next one from where it is.
            var previous = self.currentSnapshot()
            previous.timeMap = TimeMap(candles: previous.candles)
            if let oldMap = previous.timeMap, let newMap = TimeMap(candles: candles) {
                previous.isShift = oldMap.slides(to: newMap)
            }
            self.previous = previous
            self.dataSpring.value = 0.0
            self.dataSpring.velocity = 0.0
            self.dataSpring.target = 1.0
        } else {
            self.previous = nil
            self.dataSpring.value = 1.0
            self.dataSpring.target = 1.0
        }
        self.candles = candles
        self.line = PricePolyline(candles: candles)
        self.range = PriceRange(candles: candles)
        self.labels = PriceChartNode.labelStates(candles)
        if let scrubIndex = self.scrubIndex, scrubIndex >= candles.count {
            self.scrubIndex = candles.isEmpty ? nil : candles.count - 1
        }
        self.startAnimating()
        self.render()
    }

    public func setStyle(_ style: PriceChartStyle, animated: Bool) {
        self.chartStyle = style
        self.styleSpring.target = style == .candles ? 1.0 : 0.0
        if !animated {
            self.styleSpring.value = self.styleSpring.target
            self.styleSpring.velocity = 0.0
        }
        self.startAnimating()
        self.render()
    }

    /// Lays the chart flat on its bottom edge (nothing else shown), ready for `playAppearance()`.
    public func prepareAppearance() {
        self.appearSpring.value = 0.0
        self.appearSpring.velocity = 0.0
        self.appearSpring.target = 0.0
        self.render()
    }

    /// Draws the chart up from the X axis, left to right; the opening line, the labels and the live dot
    /// come in at the end.
    public func playAppearance() {
        self.appearSpring.target = 1.0
        self.startAnimating()
    }

    /// Where a point at height `y` is while the chart rises from its bottom edge: points further right
    /// start later.
    private func risenY(x: CGFloat, y: CGFloat, plotWidth: CGFloat, height: CGFloat) -> CGFloat {
        let a = max(0.0, min(1.0, self.appearSpring.value))
        if a >= 1.0 {
            return y
        }
        let stagger: CGFloat = 0.5
        let local = smoothstep(0.0, 1.0, a * (1.0 + stagger) - stagger * max(0.0, min(1.0, x / plotWidth)))
        return height + (y - height) * local
    }

    /// Puts the finger at `fraction` of the width (nil lifts it), as a scrub would (debug).
    public func debugScrub(at fraction: CGFloat?) {
        if let fraction {
            self.updateScrub(x: fraction * self.plotWidth(self.bounds.size), began: true)
        } else {
            self.endScrub()
        }
    }

    // MARK: Animation

    private func startAnimating() {
        guard self.displayLink == nil, !self.dataSpring.isSettled || !self.styleSpring.isSettled || !self.appearSpring.isSettled else {
            return
        }
        let link = CADisplayLink(target: PriceChartDisplayLinkTarget(node: self), selector: #selector(PriceChartDisplayLinkTarget.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60.0, maximum: 120.0, preferred: 120.0)
        link.add(to: .main, forMode: .common)
        self.displayLink = link
        self.lastTimestamp = nil
    }

    fileprivate func tick(_ link: CADisplayLink) {
        let dt = self.lastTimestamp.map { CGFloat(link.timestamp - $0) } ?? CGFloat(1.0 / 60.0)
        self.lastTimestamp = link.timestamp
        self.dataSpring.step(min(dt, 1.0 / 30.0))
        self.styleSpring.step(min(dt, 1.0 / 30.0))
        self.appearSpring.step(min(dt, 1.0 / 30.0))
        if self.dataSpring.isSettled {
            self.previous = nil
        }
        self.render()
        if self.dataSpring.isSettled && self.styleSpring.isSettled && self.appearSpring.isSettled {
            self.displayLink?.invalidate()
            self.displayLink = nil
        }
    }

    // MARK: State

    /// What a data transition starts from: the line, axis, color and candles as they are on screen.
    private struct Snapshot {
        var line: PricePolyline
        var range: PriceRange
        var color: UIColor
        var baseline: Double
        var candles: [PriceCandle]
        var labels: (high: LabelState, low: LabelState)?
        /// `candles`' times on screen, and whether the new candles slide in over them (same interval).
        var timeMap: TimeMap? = nil
        var isShift = false
    }

    private struct LabelState: Equatable {
        var text: String
        var u: CGFloat
        var price: Double
    }

    private static func labelStates(_ candles: [PriceCandle]) -> (high: LabelState, low: LabelState)? {
        guard let high = candles.indices.max(by: { candles[$0].high < candles[$1].high }),
              let low = candles.indices.min(by: { candles[$0].low < candles[$1].low }) else {
            return nil
        }
        let n = CGFloat(candles.count)
        return (
            LabelState(text: "", u: (CGFloat(high) + 0.5) / n, price: candles[high].high),
            LabelState(text: "", u: (CGFloat(low) + 0.5) / n, price: candles[low].low)
        )
    }

    private var progress: CGFloat {
        return max(0.0, min(1.0, self.dataSpring.value))
    }

    private func color(for candles: [PriceCandle]) -> UIColor {
        guard let first = candles.first, let last = candles.last else {
            return self.theme.up
        }
        return last.close >= first.open ? self.theme.up : self.theme.down
    }

    private func currentLine() -> PricePolyline {
        guard let previous = self.previous else {
            return self.line
        }
        return PricePolyline.blend(previous.line, self.line, self.progress)
    }

    private func currentRange() -> PriceRange {
        guard let previous = self.previous else {
            return self.range
        }
        return previous.range.interpolated(to: self.range, self.progress)
    }

    private func currentColor() -> UIColor {
        let color = self.color(for: self.candles)
        guard let previous = self.previous else {
            return color
        }
        return previous.color.mixed(with: color, self.progress)
    }

    private func currentBaseline() -> Double {
        let baseline = self.candles.first?.open ?? 0.0
        guard let previous = self.previous else {
            return baseline
        }
        return previous.baseline + (baseline - previous.baseline) * Double(self.progress)
    }

    private func currentSnapshot() -> Snapshot {
        let p = self.progress
        let showsPrevious = self.previous != nil && p < 0.5
        return Snapshot(
            line: self.currentLine(),
            range: self.currentRange(),
            color: self.currentColor(),
            baseline: self.currentBaseline(),
            candles: showsPrevious ? (self.previous?.candles ?? self.candles) : self.candles,
            labels: self.currentLabels()
        )
    }

    /// The labels' text and place now: moving from the old extremes to the new ones.
    private func currentLabels() -> (high: LabelState, low: LabelState)? {
        guard var labels = self.labels else {
            return nil
        }
        labels.high.text = self.formatPrice(labels.high.price)
        labels.low.text = self.formatPrice(labels.low.price)
        guard let previous = self.previous?.labels else {
            return labels
        }
        let p = self.progress
        func blend(_ a: LabelState, _ b: LabelState) -> LabelState {
            return LabelState(text: p < 0.5 ? a.text : b.text, u: a.u + (b.u - a.u) * p, price: a.price + (b.price - a.price) * Double(p))
        }
        return (blend(previous.high, labels.high), blend(previous.low, labels.low))
    }

    /// Where the line and the candles end.
    private func plotWidth(_ size: CGSize) -> CGFloat {
        return max(1.0, size.width - self.trailingInset)
    }

    private func bumpLiveDot() {
        guard self.isNodeLoaded else {
            return
        }
        let bump = CAKeyframeAnimation(keyPath: "transform.scale")
        bump.values = [1.0, 1.6, 1.0]
        bump.keyTimes = [0.0, 0.3, 1.0]
        bump.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut)]
        bump.duration = 0.4
        self.liveDotLayer.add(bump, forKey: "bump")
    }

    private func addLivePulse() {
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 1.0
        scale.toValue = 3.2
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0.45
        opacity.toValue = 0.0
        let group = CAAnimationGroup()
        group.animations = [scale, opacity]
        group.duration = 1.6
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.repeatCount = .infinity
        group.isRemovedOnCompletion = false
        self.livePulseLayer.add(group, forKey: "pulse")
    }

    // MARK: Rendering

    private func render() {
        guard self.isNodeLoaded else {
            return
        }
        let size = self.bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer {
            CATransaction.commit()
        }
        for layer in [self.fillLayer, self.baselineLayer, self.lineLayer, self.previousUpLayer, self.previousDownLayer, self.upLayer, self.downLayer, self.crosshairLayer, self.dotLayer] {
            layer.frame = CGRect(origin: .zero, size: size)
        }
        self.fillMaskLayer.frame = CGRect(origin: .zero, size: size)
        // A point past the plot's end, for the line's round cap under the live dot.
        self.plotLayer.frame = CGRect(x: 0.0, y: 0.0, width: self.plotWidth(size) + 1.0, height: size.height)
        self.scrubMaskLayer.frame = self.plotLayer.bounds
        let dimX = min(self.scrubDimX ?? self.plotLayer.bounds.width, self.plotLayer.bounds.width)
        self.scrubMaskLeftLayer.frame = CGRect(x: 0.0, y: 0.0, width: dimX, height: size.height)
        self.scrubMaskRightLayer.frame = CGRect(x: dimX, y: 0.0, width: max(0.0, self.plotLayer.bounds.width - dimX), height: size.height)
        self.labelsNode.frame = CGRect(origin: .zero, size: size)
        guard size.width > 0.0, size.height > 0.0, !self.candles.isEmpty else {
            for layer in [self.fillLayer, self.baselineLayer, self.lineLayer, self.previousUpLayer, self.previousDownLayer, self.upLayer, self.downLayer, self.crosshairLayer, self.dotLayer] {
                layer.isHidden = true
            }
            self.labelsNode.isHidden = true
            return
        }
        for layer in [self.fillLayer, self.baselineLayer, self.lineLayer, self.previousUpLayer, self.previousDownLayer, self.upLayer, self.downLayer] {
            layer.isHidden = false
        }
        self.labelsNode.isHidden = false

        let p = self.progress
        let s = max(0.0, min(1.0, self.styleSpring.value))
        let range = self.currentRange()
        let plotTop = self.verticalInset + self.candlesTopInset * s
        let plotHeight = max(1.0, size.height - plotTop - self.verticalInset)
        let appear = max(0.0, min(1.0, self.appearSpring.value))
        let y: (Double) -> CGFloat = { price in
            let fraction = (price - range.min) / max(range.max - range.min, .ulpOfOne)
            return plotTop + plotHeight * (1.0 - CGFloat(fraction))
        }
        let color = self.currentColor()
        let plotWidth = self.plotWidth(size)

        // Across a data transition. Candles of the same interval (live data, a refresh) are matched by their
        // time: the window slides, each candle moving from its old place and prices to its new ones and the
        // line with them, a new candle growing in at the right edge while the oldest leaves at the left
        // (the plot clips both). Another period: the old candles fade out fast while the new ones grow out
        // of the morphing line, left to right.
        var linePoints: [CGPoint] = []
        var items: [CandleItem] = []
        var previousItems: [CandleItem] = []
        var previousAlpha: CGFloat = 0.0
        let slot = plotWidth / CGFloat(self.candles.count)
        if let previous = self.previous, previous.isShift, let oldMap = previous.timeMap, let newMap = TimeMap(candles: self.candles) {
            let xOf: (Double) -> CGFloat = { t in
                (oldMap.u(t) + (newMap.u(t) - oldMap.u(t)) * p) * plotWidth
            }
            let oldLine = TimeLine(candles: previous.candles, map: oldMap)
            let newLine = TimeLine(candles: self.candles, map: newMap)
            for t in Array(Set(oldLine.t + newLine.t)).sorted() {
                let price = oldLine.value(at: t) + (newLine.value(at: t) - oldLine.value(at: t)) * Double(p)
                linePoints.append(CGPoint(x: xOf(t), y: y(price)))
            }
            var oldByTime: [Double: PriceCandle] = [:]
            for candle in previous.candles {
                oldByTime[candle.time] = candle
            }
            var newByTime: [Double: PriceCandle] = [:]
            for candle in self.candles {
                newByTime[candle.time] = candle
            }
            for t in Set(oldByTime.keys).union(newByTime.keys).sorted() {
                switch (oldByTime[t], newByTime[t]) {
                case let (a?, b?):
                    items.append(CandleItem(candle: a.interpolated(to: b, Double(p)), x: xOf(t), growth: 1.0))
                case let (nil, b?):
                    items.append(CandleItem(candle: b, x: xOf(t), growth: p))
                case let (a?, nil):
                    items.append(CandleItem(candle: a, x: xOf(t), growth: 1.0 - p))
                case (nil, nil):
                    break
                }
            }
        } else {
            let line = self.currentLine()
            linePoints = line.u.indices.map { CGPoint(x: line.u[$0] * plotWidth, y: y(line.price[$0])) }
            let n = CGFloat(self.candles.count)
            let growth: CGFloat = self.previous == nil ? 1.0 : smoothstep(0.1, 1.0, p)
            items = self.candles.enumerated().map { index, candle in
                CandleItem(candle: candle, x: (CGFloat(index) + 0.5) / n * plotWidth, growth: growth)
            }
            if let previous = self.previous {
                let m = CGFloat(previous.candles.count)
                previousItems = previous.candles.enumerated().map { index, candle in
                    CandleItem(candle: candle, x: (CGFloat(index) + 0.5) / m * plotWidth, growth: 1.0)
                }
                previousAlpha = 1.0 - smoothstep(0.0, 0.4, p)
            }
        }

        if appear < 1.0 {
            linePoints = linePoints.map { CGPoint(x: $0.x, y: self.risenY(x: $0.x, y: $0.y, plotWidth: plotWidth, height: size.height)) }
        }

        // The line and its fill, gone once the candles have grown.
        let linePath = CGMutablePath()
        for (index, point) in linePoints.enumerated() {
            if index == 0 {
                linePath.move(to: point)
            } else {
                linePath.addLine(to: point)
            }
        }
        self.lineLayer.path = linePath
        self.lineLayer.strokeColor = color.cgColor
        self.lineLayer.opacity = Float(1.0 - smoothstep(0.35, 0.95, s))

        let fillPath = linePath.mutableCopy() ?? CGMutablePath()
        fillPath.addLine(to: CGPoint(x: linePoints.last?.x ?? plotWidth, y: size.height))
        fillPath.addLine(to: CGPoint(x: linePoints.first?.x ?? 0.0, y: size.height))
        fillPath.closeSubpath()
        self.fillMaskLayer.path = fillPath
        self.fillLayer.colors = [color.withAlphaComponent(0.2).cgColor, color.withAlphaComponent(0.0).cgColor]
        self.fillLayer.startPoint = CGPoint(x: 0.5, y: plotTop / size.height)
        self.fillLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        self.fillLayer.opacity = Float(1.0 - smoothstep(0.0, 0.5, s))

        // The opening price.
        let baselineY = floorToScreenPixels(y(self.currentBaseline())) + 0.5
        let baselinePath = CGMutablePath()
        baselinePath.move(to: CGPoint(x: 0.0, y: baselineY))
        baselinePath.addLine(to: CGPoint(x: size.width, y: baselineY))
        self.baselineLayer.path = baselinePath
        self.baselineLayer.strokeColor = self.theme.baseline.cgColor
        self.baselineLayer.opacity = Float(smoothstep(0.5, 1.0, appear))

        // The candles, growing out of the line left to right.
        let candlesAlpha = Float(min(1.0, s * 6.0))
        self.drawCandles(items, slot: slot, plotWidth: plotWidth, style: s, y: y, up: self.upLayer, down: self.downLayer)
        self.upLayer.opacity = candlesAlpha
        self.downLayer.opacity = candlesAlpha
        if !previousItems.isEmpty, s > 0.0, previousAlpha > 0.0, let previous = self.previous {
            self.drawCandles(previousItems, slot: plotWidth / CGFloat(previous.candles.count), plotWidth: plotWidth, style: s, y: y, up: self.previousUpLayer, down: self.previousDownLayer)
            self.previousUpLayer.opacity = candlesAlpha * Float(previousAlpha)
        } else {
            self.previousUpLayer.path = nil
            self.previousDownLayer.path = nil
            self.previousUpLayer.opacity = 0.0
        }
        self.previousDownLayer.opacity = self.previousUpLayer.opacity

        // The live dot on the line's end, bolder than the line: the line's only, so it fades with it as the
        // candles grow; not while scrubbing.
        let liveCenter = CGPoint(x: plotWidth, y: lineY(at: plotWidth, linePoints) ?? y(self.candles[self.candles.count - 1].close))
        let showsLive = self.showsLiveDot && self.scrubIndex == nil
        self.liveDotLayer.position = liveCenter
        self.livePulseLayer.position = liveCenter
        self.liveDotLayer.backgroundColor = color.cgColor
        self.livePulseLayer.backgroundColor = color.cgColor
        self.liveDotLayer.isHidden = !showsLive || self.lineLayer.opacity <= 0.0
        self.livePulseLayer.isHidden = self.liveDotLayer.isHidden
        self.liveDotLayer.opacity = self.lineLayer.opacity * Float(smoothstep(0.85, 1.0, appear))
        self.livePulseLayer.isHidden = self.livePulseLayer.isHidden || appear < 1.0
        if showsLive && self.livePulseLayer.animation(forKey: "pulse") == nil {
            self.addLivePulse()
        }

        self.renderLabels(size: size, y: y)
        self.renderScrub(size: size, y: y, color: color, style: s, linePoints: linePoints)
    }

    private struct CandleItem {
        var candle: PriceCandle
        var x: CGFloat
        /// 0: still a point on the line, 1: grown (times the style's own growth).
        var growth: CGFloat
    }

    private func drawCandles(_ items: [CandleItem], slot: CGFloat, plotWidth: CGFloat, style s: CGFloat, y: (Double) -> CGFloat, up: CAShapeLayer, down: CAShapeLayer) {
        guard s > 0.0, !items.isEmpty else {
            up.path = nil
            down.path = nil
            return
        }
        let bodyWidth = max(1.5, min(slot * 0.62, 10.0))
        let lineWidth = PriceChartNode.lineWidth
        // How far the wave runs behind: the last candle starts growing when the first is 60% grown.
        let stagger: CGFloat = 0.6
        let upPath = CGMutablePath()
        let downPath = CGMutablePath()
        for item in items {
            let candle = item.candle
            let x = item.x
            guard x > -slot, x < plotWidth + slot else {
                continue
            }
            let u = max(0.0, min(1.0, x / plotWidth))
            let t = smoothstep(0.0, 1.0, s * item.growth * (1.0 + stagger) - stagger * u)
            guard t > 0.0 else {
                continue
            }
            let rise = { (value: CGFloat) in self.risenY(x: x, y: value, plotWidth: plotWidth, height: up.bounds.height) }
            let closeY = rise(y(candle.close))
            let openY = closeY + (rise(y(candle.open)) - closeY) * t
            let highY = closeY + (rise(y(candle.high)) - closeY) * t
            let lowY = closeY + (rise(y(candle.low)) - closeY) * t
            let width = lineWidth + (bodyWidth - lineWidth) * t
            let minHeight = lineWidth + (1.0 - lineWidth) * t
            var top = min(closeY, openY)
            var bottom = max(closeY, openY)
            if bottom - top < minHeight {
                let mid = (top + bottom) / 2.0
                top = mid - minHeight / 2.0
                bottom = mid + minHeight / 2.0
            }
            let wickWidth = lineWidth + (1.0 - lineWidth) * t
            let path = candle.isUp ? upPath : downPath
            // Rounded bodies (a third of the width, never past half the height, so a flat candle stays a
            // capsule) and wicks with round ends.
            let body = CGRect(x: x - width / 2.0, y: top, width: width, height: bottom - top)
            let bodyRadius = min(width / 3.0, body.height / 2.0)
            path.addRoundedRect(in: body, cornerWidth: bodyRadius, cornerHeight: bodyRadius)
            let wick = CGRect(x: x - wickWidth / 2.0, y: highY, width: wickWidth, height: max(0.0, lowY - highY))
            let wickRadius = min(wickWidth / 2.0, wick.height / 2.0)
            path.addRoundedRect(in: wick, cornerWidth: wickRadius, cornerHeight: wickRadius)
        }
        up.path = upPath
        up.fillColor = self.theme.up.cgColor
        down.path = downPath
        down.fillColor = self.theme.down.cgColor
    }

    private func renderLabels(size: CGSize, y: (Double) -> CGFloat) {
        guard let labels = self.currentLabels() else {
            self.highLabelNode.isHidden = true
            self.lowLabelNode.isHidden = true
            return
        }
        // A changing text dips out and back in around the middle of the transition.
        var alpha: CGFloat = 1.0
        if let previous = self.previous?.labels, previous.high.text != self.formatPrice(self.labels?.high.price ?? 0.0) || previous.low.text != self.formatPrice(self.labels?.low.price ?? 0.0) {
            alpha = abs(self.progress * 2.0 - 1.0)
        }
        for (node, state, isHigh) in [(self.highLabelNode, labels.high, true), (self.lowLabelNode, labels.low, false)] {
            node.isHidden = false
            if node.attributedText?.string != state.text {
                node.attributedText = NSAttributedString(string: state.text, font: self.theme.labelFont, textColor: self.theme.label)
            }
            let labelSize = node.updateLayout(size)
            let x = max(self.labelSideInset, min(size.width - labelSize.width - self.labelSideInset, state.u * self.plotWidth(size) - labelSize.width / 2.0))
            let pointY = y(state.price)
            let labelY = isHigh ? pointY - 4.0 - labelSize.height : pointY + 4.0
            node.frame = CGRect(origin: CGPoint(x: floorToScreenPixels(x), y: floorToScreenPixels(max(0.0, min(size.height - labelSize.height, labelY)))), size: labelSize)
            node.alpha = alpha * smoothstep(0.7, 1.0, max(0.0, min(1.0, self.appearSpring.value)))
        }
    }

    private func renderScrub(size: CGSize, y: (Double) -> CGFloat, color: UIColor, style s: CGFloat, linePoints: [CGPoint]) {
        guard let index = self.scrubIndex, index < self.candles.count else {
            self.crosshairLayer.isHidden = true
            self.dotLayer.isHidden = true
            return
        }
        self.crosshairLayer.isHidden = false
        self.dotLayer.isHidden = false
        let candle = self.candles[index]
        // As a line the crosshair and dot glide with the finger along the line (Stocks); as candles they sit on
        // the scrubbed candle's center. Stepping from candle to candle on the line read as jerky (8 pt steps).
        let plotWidth = self.plotWidth(size)
        let snappedX = (CGFloat(index) + 0.5) / CGFloat(self.candles.count) * plotWidth
        let fingerX = min(plotWidth, max(0.0, self.scrubX ?? snappedX))
        let x = floorToScreenPixels(fingerX + (snappedX - fingerX) * s) + 0.5
        // The fade starts at the crosshair on the line, past the scrubbed candle's body as candles.
        let bodyHalfWidth = max(1.5, min(self.plotWidth(size) / CGFloat(self.candles.count) * 0.62, 10.0)) / 2.0
        let dimX = x + (bodyHalfWidth + 1.0) * s
        if self.scrubDimX != dimX {
            self.scrubDimX = dimX
            self.scrubMaskLeftLayer.frame = CGRect(x: 0.0, y: 0.0, width: dimX, height: size.height)
            self.scrubMaskRightLayer.frame = CGRect(x: dimX, y: 0.0, width: max(0.0, self.plotLayer.bounds.width - dimX), height: size.height)
        }
        // From just above the plot: as candles, the candle's prices line sits over the chart's top.
        let crosshairTop = max(0.0, self.verticalInset + self.candlesTopInset * s - 12.0)
        let crosshairPath = CGMutablePath()
        crosshairPath.move(to: CGPoint(x: x, y: crosshairTop))
        crosshairPath.addLine(to: CGPoint(x: x, y: size.height))
        self.crosshairLayer.path = crosshairPath
        self.crosshairLayer.strokeColor = self.theme.crosshair.cgColor

        let lineDotY = lineY(at: x, linePoints) ?? y(candle.close)
        let center = CGPoint(x: x, y: lineDotY + (y(candle.close) - lineDotY) * s)
        let radius: CGFloat = 5.0
        self.dotLayer.path = CGPath(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2.0, height: radius * 2.0), transform: nil)
        let candleColor = candle.isUp ? self.theme.up : self.theme.down
        self.dotLayer.fillColor = color.mixed(with: candleColor, s).cgColor
        self.dotLayer.strokeColor = self.theme.background.cgColor
    }

    // MARK: Scrubbing

    @objc private func scrubGesture(_ recognizer: UIGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed:
            self.updateScrub(x: recognizer.location(in: self.view).x, began: recognizer.state == .began)
        case .ended, .cancelled, .failed:
            self.endScrub()
        default:
            break
        }
    }

    private func updateScrub(x: CGFloat, began: Bool) {
        guard !self.candles.isEmpty, self.bounds.width > 0.0 else {
            return
        }
        if began {
            // The list under the card mustn't scroll along with the finger.
            var view = self.view.superview
            while let current = view {
                if let scrollView = current as? UIScrollView {
                    scrollView.panGestureRecognizer.isEnabled = false
                    scrollView.panGestureRecognizer.isEnabled = true
                }
                view = current.superview
            }
            if self.scrubIndex == nil {
                ContainedViewLayoutTransition.animated(duration: 0.2, curve: .easeInOut).updateAlpha(node: self.labelsNode, alpha: 0.0)
                self.animateScrubDim(to: PriceChartNode.scrubDimmedAlpha)
            }
            self.selectionFeedback.prepare()
        }
        let index = max(0, min(self.candles.count - 1, Int(x / self.plotWidth(self.bounds.size) * CGFloat(self.candles.count))))
        self.scrubX = x
        // The crosshair moves on every change; the candle (labels, haptic) only when it's another one.
        guard index != self.scrubIndex else {
            self.render()
            return
        }
        if self.scrubIndex != nil {
            self.selectionFeedback.selectionChanged()
        }
        self.scrubIndex = index
        self.render()
        self.scrubbingChanged?(index)
    }

    private func endScrub() {
        guard self.scrubIndex != nil else {
            return
        }
        self.scrubIndex = nil
        self.scrubX = nil
        ContainedViewLayoutTransition.animated(duration: 0.2, curve: .easeInOut).updateAlpha(node: self.labelsNode, alpha: 1.0)
        self.animateScrubDim(to: 1.0)
        self.render()
        self.scrubbingChanged?(nil)
    }

    /// Fades the part after the finger to `opacity` (and back to 1 on release, the split staying where the
    /// finger was until it's gone).
    private func animateScrubDim(to opacity: Float) {
        let layer = self.scrubMaskRightLayer
        let from = layer.presentation()?.opacity ?? layer.opacity
        layer.opacity = opacity
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = from
        animation.toValue = opacity
        animation.duration = 0.2
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(animation, forKey: "opacity")
    }

    fileprivate func shouldBeginScrub(_ recognizer: UIGestureRecognizer) -> Bool {
        guard !self.candles.isEmpty else {
            return false
        }
        // A drag scrubs only sideways; a vertical one is the list's.
        if let pan = recognizer as? UIPanGestureRecognizer {
            let velocity = pan.velocity(in: self.view)
            return abs(velocity.x) > abs(velocity.y) * 1.2
        }
        return true
    }
}

private final class PriceChartGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    weak var node: PriceChartNode?

    init(node: PriceChartNode) {
        self.node = node
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        return self.node?.shouldBeginScrub(gestureRecognizer) ?? false
    }

    /// The press and the drag hand over to each other.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return otherGestureRecognizer.view === gestureRecognizer.view
    }
}

/// Holds the node weakly: a display link retains its target.
private final class PriceChartDisplayLinkTarget: NSObject {
    weak var node: PriceChartNode?

    init(node: PriceChartNode) {
        self.node = node
    }

    @objc func tick(_ link: CADisplayLink) {
        guard let node = self.node else {
            link.invalidate()
            return
        }
        node.tick(link)
    }
}

// MARK: - Geometry

/// A spring toward a target, stepped by the display link in 1/240 s substeps.
struct PriceChartSpring {
    var value: CGFloat
    var velocity: CGFloat = 0.0
    var target: CGFloat
    let stiffness: CGFloat
    let damping: CGFloat

    init(value: CGFloat, response: CGFloat, dampingRatio: CGFloat) {
        self.value = value
        self.target = value
        self.stiffness = pow(2.0 * .pi / response, 2.0)
        self.damping = 4.0 * .pi * dampingRatio / response
    }

    var isSettled: Bool {
        return abs(self.value - self.target) < 0.0005 && abs(self.velocity) < 0.002
    }

    mutating func step(_ dt: CGFloat) {
        var remaining = dt
        while remaining > 0.0 {
            let h = min(remaining, 1.0 / 240.0)
            let force = -self.stiffness * (self.value - self.target) - self.damping * self.velocity
            self.velocity += force * h
            self.value += self.velocity * h
            remaining -= h
        }
        if self.isSettled {
            self.value = self.target
            self.velocity = 0.0
        }
    }
}

/// The line through a period's candles, across the whole width: from the first open at the left edge,
/// through each close at its candle's center, to the last close at the right edge. `u` runs 0…1.
struct PricePolyline {
    var u: [CGFloat]
    var price: [Double]

    init(u: [CGFloat], price: [Double]) {
        self.u = u
        self.price = price
    }

    init(candles: [PriceCandle]) {
        guard let first = candles.first, let last = candles.last else {
            self.init(u: [], price: [])
            return
        }
        let n = CGFloat(candles.count)
        var u: [CGFloat] = [0.0]
        var price: [Double] = [first.open]
        for (index, candle) in candles.enumerated() {
            u.append((CGFloat(index) + 0.5) / n)
            price.append(candle.close)
        }
        u.append(1.0)
        price.append(last.close)
        self.init(u: u, price: price)
    }

    func value(at x: CGFloat) -> Double {
        guard let first = self.u.first, let last = self.u.last else {
            return 0.0
        }
        if x <= first {
            return self.price[0]
        }
        if x >= last {
            return self.price[self.price.count - 1]
        }
        var lower = 0
        var upper = self.u.count - 1
        while upper - lower > 1 {
            let mid = (lower + upper) / 2
            if self.u[mid] <= x {
                lower = mid
            } else {
                upper = mid
            }
        }
        let span = self.u[upper] - self.u[lower]
        let t = span > 0.0 ? Double((x - self.u[lower]) / span) : 0.0
        return self.price[lower] + (self.price[upper] - self.price[lower]) * t
    }

    /// Both lines sampled at all of their points: at 0 it's exactly `a`, at 1 exactly `b`.
    static func blend(_ a: PricePolyline, _ b: PricePolyline, _ t: CGFloat) -> PricePolyline {
        if a.u.isEmpty || t >= 1.0 {
            return b
        }
        var u = Array(Set(a.u + b.u)).sorted()
        u.removeAll(where: { $0 < 0.0 || $0 > 1.0 })
        let price = u.map { x in
            a.value(at: x) + (b.value(at: x) - a.value(at: x)) * Double(t)
        }
        return PricePolyline(u: u, price: price)
    }
}

/// The price axis: the period's lowest low to its highest high.
struct PriceRange {
    var min: Double
    var max: Double

    init(min: Double, max: Double) {
        self.min = min
        self.max = max
    }

    init(candles: [PriceCandle]) {
        var low = candles.map(\.low).min() ?? 0.0
        var high = candles.map(\.high).max() ?? 1.0
        // A flat period still gets an axis.
        let minimumSpan = Swift.max(abs(high) * 0.002, 0.000001)
        if high - low < minimumSpan {
            let mid = (high + low) / 2.0
            low = mid - minimumSpan / 2.0
            high = mid + minimumSpan / 2.0
        }
        self.init(min: low, max: high)
    }

    func interpolated(to other: PriceRange, _ t: CGFloat) -> PriceRange {
        let t = Double(t)
        return PriceRange(min: self.min + (other.min - self.min) * t, max: self.max + (other.max - self.max) * t)
    }
}

private func smoothstep(_ edge0: CGFloat, _ edge1: CGFloat, _ x: CGFloat) -> CGFloat {
    let t = max(0.0, min(1.0, (x - edge0) / (edge1 - edge0)))
    return t * t * (3.0 - 2.0 * t)
}

extension UIColor {
    func mixed(with other: UIColor, _ t: CGFloat) -> UIColor {
        if t <= 0.0 {
            return self
        }
        if t >= 1.0 {
            return other
        }
        var r1: CGFloat = 0.0, g1: CGFloat = 0.0, b1: CGFloat = 0.0, a1: CGFloat = 0.0
        var r2: CGFloat = 0.0, g2: CGFloat = 0.0, b2: CGFloat = 0.0, a2: CGFloat = 0.0
        self.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(red: r1 + (r2 - r1) * t, green: g1 + (g2 - g1) * t, blue: b1 + (b2 - b1) * t, alpha: a1 + (a2 - a1) * t)
    }
}

/// A period's candles placed by time: a candle's open time maps to its center, `u` 0…1 across the plot.
struct TimeMap {
    var start: Double
    var interval: Double
    var count: Int

    init?(candles: [PriceCandle]) {
        guard let first = candles.first, let last = candles.last else {
            return nil
        }
        self.start = first.time
        self.count = candles.count
        self.interval = candles.count > 1 ? (last.time - first.time) / Double(candles.count - 1) : 1.0
    }

    func u(_ time: Double) -> CGFloat {
        return CGFloat(((time - self.start) / self.interval + 0.5) / Double(self.count))
    }

    /// The same interval, overlapping: the new candles continue these, so the window slides.
    func slides(to other: TimeMap) -> Bool {
        guard self.count > 1, other.count > 1, abs(self.interval - other.interval) < other.interval * 0.01 else {
            return false
        }
        let end = self.start + self.interval * Double(self.count - 1)
        let otherEnd = other.start + other.interval * Double(other.count - 1)
        return other.start <= end && self.start <= otherEnd
    }
}

/// `PricePolyline` in time: the first open half an interval before the first candle, the closes, the last
/// close half an interval after the last.
struct TimeLine {
    var t: [Double]
    var price: [Double]

    init(candles: [PriceCandle], map: TimeMap) {
        var t: [Double] = []
        var price: [Double] = []
        if let first = candles.first, let last = candles.last {
            t.append(first.time - map.interval / 2.0)
            price.append(first.open)
            for candle in candles {
                t.append(candle.time)
                price.append(candle.close)
            }
            t.append(last.time + map.interval / 2.0)
            price.append(last.close)
        }
        self.t = t
        self.price = price
    }

    func value(at x: Double) -> Double {
        guard let first = self.t.first, let last = self.t.last else {
            return 0.0
        }
        if x <= first {
            return self.price[0]
        }
        if x >= last {
            return self.price[self.price.count - 1]
        }
        var lower = 0
        var upper = self.t.count - 1
        while upper - lower > 1 {
            let mid = (lower + upper) / 2
            if self.t[mid] <= x {
                lower = mid
            } else {
                upper = mid
            }
        }
        let span = self.t[upper] - self.t[lower]
        let f = span > 0.0 ? (x - self.t[lower]) / span : 0.0
        return self.price[lower] + (self.price[upper] - self.price[lower]) * f
    }
}

/// The line's height at `x` (its points run left to right).
private func lineY(at x: CGFloat, _ points: [CGPoint]) -> CGFloat? {
    guard let first = points.first, let last = points.last else {
        return nil
    }
    if x <= first.x {
        return first.y
    }
    if x >= last.x {
        return last.y
    }
    for index in 1 ..< points.count where points[index].x >= x {
        let a = points[index - 1]
        let b = points[index]
        let f = b.x > a.x ? (x - a.x) / (b.x - a.x) : 0.0
        return a.y + (b.y - a.y) * f
    }
    return last.y
}

extension PriceCandle {
    func interpolated(to other: PriceCandle, _ t: Double) -> PriceCandle {
        return PriceCandle(
            time: other.time,
            open: self.open + (other.open - self.open) * t,
            high: self.high + (other.high - self.high) * t,
            low: self.low + (other.low - self.low) * t,
            close: self.close + (other.close - self.close) * t
        )
    }
}
