// From FeedPrototype (github.com/IlyaGrshin/FeedPrototype, Packages/PriceChart, commit 535d3c1), GPL-2.0.

import Foundation
import UIKit
import Display

/// One candle: the price at the interval's start, its extremes and its last price.
public struct PriceCandle: Equatable, Sendable {
    /// The interval's start, seconds since 1970.
    public var time: Double
    public var open: Double
    public var high: Double
    public var low: Double
    public var close: Double

    public init(time: Double, open: Double, high: Double, low: Double, close: Double) {
        self.time = time
        self.open = open
        self.high = high
        self.low = low
        self.close = close
    }

    public var isUp: Bool {
        return self.close >= self.open
    }
}

/// How the candles are drawn: a line through their closes (with a fill under it), or candlesticks.
public enum PriceChartStyle: Equatable, Sendable {
    case line
    case candles
}

public struct PriceChartTheme {
    /// The line and the rising candles when the period went up, as iOS draws gains.
    public var up: UIColor
    public var down: UIColor
    /// The dashed line at the period's opening price.
    public var baseline: UIColor
    /// The high and low labels.
    public var label: UIColor
    public var labelFont: UIFont
    public var crosshair: UIColor
    /// Behind the chart: the scrubbing dot's ring.
    public var background: UIColor

    public init(
        up: UIColor = UIColor(rgb: 0x34C759),
        down: UIColor = UIColor(rgb: 0xFF3B30),
        baseline: UIColor = UIColor(rgb: 0xB9B9BE),
        label: UIColor = UIColor(rgb: 0x8E8E93),
        labelFont: UIFont = UIFont.monospacedDigitSystemFont(ofSize: 11.0, weight: .medium),
        crosshair: UIColor = UIColor(rgb: 0xB9B9BE),
        background: UIColor = .white
    ) {
        self.up = up
        self.down = down
        self.baseline = baseline
        self.label = label
        self.labelFont = labelFont
        self.crosshair = crosshair
        self.background = background
    }
}
