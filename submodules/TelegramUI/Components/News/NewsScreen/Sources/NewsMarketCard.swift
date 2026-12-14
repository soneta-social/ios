import Foundation
import UIKit
import AsyncDisplayKit
import Display
import ComponentFlow
import TelegramPresentationData
import MultilineTextComponent
import AnimatedTextComponent
import SegmentControlComponent
import NewsFeedSupport
import NewsPriceChart

/// A cashtag's market (FeedPrototype's `$GRAM` card): the candles of each period the card has shown, loaded from
/// Bybit's public spot API, Binance's public market data if Bybit fails (`NewsMarket.swift`), and the coin's logo.
/// Telegram's API has no market data. Owned by the search for the cashtag it shows; the card only reads it and reports
/// the user's choices, so its state survives CoreList recycling the card's view.
final class NewsMarketModel {
    enum Status {
        /// The first period's candles are on their way: no card yet.
        case loading
        case loaded
        /// Neither exchange trades the ticker against USDT (or none answered): no card.
        case unavailable
    }

    let ticker: String
    let symbol: String
    private(set) var status: Status = .loading
    private(set) var period: NewsMarketPeriod = .day
    private(set) var style: PriceChartStyle = .line
    private(set) var candles: [NewsMarketPeriod: [NewsMarketCandle]] = [:]
    /// The exchange the shown candles came from.
    private(set) var exchange: String?
    /// The coin's logo: Binance's, else CoinGecko's best ranked coin of the ticker (`newsParseCoinGeckoLogoUrl`). Nil
    /// while it loads and for a coin neither has, when the card shows the ticker's letters.
    private(set) var logo: UIImage?
    /// Bumped on every change, so a card component built from the model compares unequal.
    private(set) var version = 0
    /// The card has drawn its chart up from the axis once; it does not again when the list makes its view anew.
    var didPlayAppearance = false
    var updated: (() -> Void)?

    private var tasks: [URLSessionDataTask] = []
    private var refreshTimer: Foundation.Timer?
    private var loading = Set<NewsMarketPeriod>()

    private enum LogoLoad {
        case none
        case binance
        /// Binance has no logo: CoinGecko is asked once the candles have come.
        case waitingForMarket
        case coinGecko
        case done
    }
    private var logoLoad: LogoLoad = .none

    /// Logos by ticker for the session, and the tickers found to have none: the search makes a model per query, and
    /// CoinGecko answers only a few requests a minute.
    private static let logos = NSCache<NSString, UIImage>()
    private static var tickersWithoutLogo = Set<String>()

    /// The fallback is short: a blocked network holds a request until it times out.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8.0
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    init?(ticker: String) {
        guard let symbol = newsMarketSymbol(ticker: ticker) else {
            return nil
        }
        self.ticker = ticker
        self.symbol = symbol
        self.logo = NewsMarketModel.logos.object(forKey: ticker as NSString)
    }

    deinit {
        self.stop()
    }

    /// Loads the shown period, and again every minute while the card exists, so the last candle follows the price.
    func start() {
        self.load(self.period)
        self.loadLogo()
        self.refreshTimer?.invalidate()
        self.refreshTimer = Foundation.Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true, block: { [weak self] _ in
            guard let self, self.status == .loaded else {
                return
            }
            self.load(self.period)
        })
    }

    func stop() {
        self.refreshTimer?.invalidate()
        self.refreshTimer = nil
        for task in self.tasks {
            task.cancel()
        }
        self.tasks.removeAll()
        self.loading.removeAll()
        if self.logoLoad != .done {
            self.logoLoad = .none
        }
    }

    func select(period: NewsMarketPeriod) {
        guard period != self.period else {
            return
        }
        self.period = period
        self.changed()
        self.load(period)
    }

    func toggleStyle() {
        self.style = self.style == .line ? .candles : .line
        self.changed()
    }

    var currentCandles: [NewsMarketCandle] {
        return self.candles[self.period] ?? []
    }

    private func changed() {
        self.version += 1
        self.updated?()
    }

    private func load(_ period: NewsMarketPeriod) {
        guard !self.loading.contains(period) else {
            return
        }
        self.loading.insert(period)
        self.fetch(url: newsBybitKlineUrl(symbol: self.symbol, period: period), parse: newsParseBybitCandles, completion: { [weak self] candles in
            guard let self else {
                return
            }
            if let candles {
                self.received(candles, period: period, exchange: "Bybit")
                return
            }
            self.fetch(url: newsBinanceKlineUrl(symbol: self.symbol, period: period), parse: newsParseBinanceCandles, completion: { [weak self] candles in
                guard let self else {
                    return
                }
                if let candles {
                    self.received(candles, period: period, exchange: "Binance")
                } else {
                    self.loading.remove(period)
                    if self.status == .loading {
                        self.status = .unavailable
                        self.changed()
                    }
                }
            })
        })
    }

    private func received(_ candles: [NewsMarketCandle], period: NewsMarketPeriod, exchange: String) {
        self.loading.remove(period)
        self.candles[period] = candles
        self.exchange = exchange
        self.status = .loaded
        self.changed()
        self.loadLogoFallback()
    }

    /// Binance's logo by the ticker, from the start: most cashtags are Binance's coins, whose logo is then in the card's
    /// first frame. Without one, CoinGecko's search names it (`loadLogoFallback`), once the candles show the ticker
    /// trades: a query typed letter by letter is not looked up there at every letter.
    private func loadLogo() {
        let ticker = self.ticker
        guard self.logo == nil, self.logoLoad == .none, !NewsMarketModel.tickersWithoutLogo.contains(ticker) else {
            return
        }
        self.logoLoad = .binance
        self.fetch(url: newsBinanceLogoUrl(ticker: ticker), parse: newsMarketDecodeLogo, completion: { [weak self] image in
            // `stop()` cancels the requests, which then answer nil: each step goes on only while its load is current.
            guard let self, self.logoLoad == .binance else {
                return
            }
            if let image {
                self.received(logo: image)
            } else {
                self.logoLoad = .waitingForMarket
                if self.status == .loaded {
                    self.loadLogoFallback()
                }
            }
        })
    }

    private func loadLogoFallback() {
        let ticker = self.ticker
        guard self.logoLoad == .waitingForMarket else {
            return
        }
        self.logoLoad = .coinGecko
        // An answer that is no search result (a rate limit's page) is nil; one without the coin is `.some(nil)`.
        self.fetch(url: newsCoinGeckoSearchUrl(ticker: ticker), parse: { data -> String?? in
            guard (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else {
                return nil
            }
            return .some(newsParseCoinGeckoLogoUrl(data, ticker: ticker))
        }, completion: { [weak self] answer in
            guard let self, self.logoLoad == .coinGecko else {
                return
            }
            guard let answer else {
                self.logoLoad = .done
                return
            }
            guard let url = answer else {
                self.logoLoad = .done
                NewsMarketModel.tickersWithoutLogo.insert(ticker)
                return
            }
            self.fetch(url: url, parse: newsMarketDecodeLogo, completion: { [weak self] image in
                guard let self, self.logoLoad == .coinGecko else {
                    return
                }
                if let image {
                    self.received(logo: image)
                } else {
                    self.logoLoad = .done
                }
            })
        })
    }

    private func received(logo: UIImage) {
        self.logoLoad = .done
        NewsMarketModel.logos.setObject(logo, forKey: self.ticker as NSString)
        self.logo = logo
        self.changed()
    }

    /// `parse` runs on the session's queue, given the body of a 2xx answer only.
    private func fetch<T>(url: String, parse: @escaping (Data) -> T?, completion: @escaping (T?) -> Void) {
        guard let url = URL(string: url) else {
            completion(nil)
            return
        }
        let task = NewsMarketModel.session.dataTask(with: url, completionHandler: { data, response, _ in
            var result: T?
            if let data, let response = response as? HTTPURLResponse, (200 ..< 300).contains(response.statusCode) {
                result = parse(data)
            }
            DispatchQueue.main.async {
                completion(result)
            }
        })
        self.tasks.removeAll(where: { $0.state == .completed })
        self.tasks.append(task)
        task.resume()
    }
}

/// The card on top of a cashtag's search results: the ticker, the price and its change over the period (or at the
/// candle under the finger), the chart, the periods and the line / candles switch. No "Buy": Soneta sells nothing.
/// On the chat's wallpaper (Bubbles) it is a bubble (`card`).
final class NewsMarketCardComponent: Component {
    /// The bubble the card stands on over the wallpaper, as a sponsored post's row in Bubbles (`drawsBubbleCard`): the
    /// incoming bubble's fill and corner radius, `NewsBubblePostMetrics.bottomSpacing` in from the row's sides and above
    /// the next row; no separator.
    struct Card: Equatable {
        let fill: UIColor
        let cornerRadius: CGFloat
    }

    let model: NewsMarketModel
    let version: Int
    let theme: PresentationTheme
    let card: Card?

    init(model: NewsMarketModel, theme: PresentationTheme, card: Card? = nil) {
        self.model = model
        self.version = model.version
        self.theme = theme
        self.card = card
    }

    static func ==(lhs: NewsMarketCardComponent, rhs: NewsMarketCardComponent) -> Bool {
        return lhs.model === rhs.model && lhs.version == rhs.version && lhs.theme === rhs.theme && lhs.card == rhs.card
    }

    enum Layout {
        static let padding: CGFloat = 16.0
        static let top: CGFloat = 12.0
        static let iconSize: CGFloat = 40.0
        static let priceTop: CGFloat = top + iconSize + 12.0
        static let priceHeight: CGFloat = 41.0
        static let changeHeight: CGFloat = 20.0
        /// As candles, the candle's open, high, low and close on a line over the chart's top.
        static let candleLineHeight: CGFloat = 18.0
        static let chartTop: CGFloat = priceTop + priceHeight + 2.0 + changeHeight + 8.0
        static let chartHeight: CGFloat = 196.0
        static let controlsTop: CGFloat = chartTop + chartHeight + 8.0
        static let controlsHeight: CGFloat = 34.0
        static let height: CGFloat = controlsTop + controlsHeight + 16.0
    }

    final class View: UIView {
        /// Everything the card shows: the row's whole width, or the bubble's (`card`), which it draws.
        private let contentView = UIView()
        private let iconView = UIImageView()
        private let title = ComponentView<Empty>()
        private let subtitle = ComponentView<Empty>()
        private let price = ComponentView<Empty>()
        private let change = ComponentView<Empty>()
        private let candleLine = ComponentView<Empty>()
        private let periods = ComponentView<Empty>()
        private let styleButton = HighlightTrackingButton()
        private let styleIconView = UIImageView()
        private let separator = UIView()
        private let chartNode: PriceChartNode

        private var component: NewsMarketCardComponent?
        private var appliedVersion: Int?
        private var appliedTheme: PresentationTheme?
        private var appliedCard: Card?
        private var appliedLogo: UIImage?
        private var scrubIndex: Int?

        override init(frame: CGRect) {
            self.chartNode = PriceChartNode()
            super.init(frame: frame)

            self.contentView.layer.cornerCurve = .continuous
            self.addSubview(self.contentView)

            self.iconView.layer.cornerRadius = Layout.iconSize / 2.0
            self.iconView.clipsToBounds = true
            self.iconView.contentMode = .scaleAspectFill
            self.contentView.addSubview(self.iconView)

            self.styleButton.layer.cornerRadius = Layout.controlsHeight / 2.0
            self.styleButton.addSubview(self.styleIconView)
            self.styleButton.addTarget(self, action: #selector(self.stylePressed), for: .touchUpInside)
            self.styleButton.highligthedChanged = { [weak self] highlighted in
                guard let self else {
                    return
                }
                UIView.animate(withDuration: highlighted ? 0.15 : 0.3, delay: 0.0, usingSpringWithDamping: highlighted ? 1.0 : 0.6, initialSpringVelocity: 0.0, options: [.allowUserInteraction, .beginFromCurrentState], animations: {
                    self.styleButton.transform = highlighted ? CGAffineTransform(scaleX: 1.12, y: 1.12) : .identity
                })
            }
            self.contentView.addSubview(self.styleButton)
            self.contentView.addSubview(self.separator)

            self.chartNode.formatPrice = { newsMarketPriceText($0) }
            self.chartNode.candlesTopInset = Layout.candleLineHeight + 2.0
            self.chartNode.labelSideInset = Layout.padding
            self.chartNode.scrubbingChanged = { [weak self] index in
                guard let self else {
                    return
                }
                self.scrubIndex = index
                self.updateTexts(animated: index == nil)
            }
            self.contentView.addSubview(self.chartNode.view)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        @objc private func stylePressed() {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self.component?.model.toggleStyle()
        }

        func update(component: NewsMarketCardComponent, availableSize: CGSize) -> CGSize {
            let isNewModel = self.component?.model !== component.model
            self.component = component
            let model = component.model
            let theme = component.theme
            let card = component.card
            let cardInset: CGFloat = card != nil ? NewsBubblePostMetrics.bottomSpacing : 0.0
            let width = max(1.0, availableSize.width - cardInset * 2.0)
            let animated = !isNewModel && self.appliedVersion != nil

            self.contentView.frame = CGRect(x: cardInset, y: 0.0, width: width, height: Layout.height)
            self.contentView.backgroundColor = card?.fill
            self.contentView.layer.cornerRadius = card?.cornerRadius ?? 0.0
            // The chart's crosshair and its labels stay inside the bubble.
            self.contentView.clipsToBounds = card != nil
            self.separator.isHidden = card != nil

            let themeChanged = self.appliedTheme !== theme || self.appliedCard != card
            if themeChanged {
                self.appliedTheme = theme
                self.appliedCard = card
                self.chartNode.theme = PriceChartTheme(
                    up: UIColor(rgb: 0x34C759),
                    down: UIColor(rgb: 0xFF3B30),
                    baseline: theme.list.itemPlainSeparatorColor,
                    label: theme.list.itemSecondaryTextColor,
                    crosshair: theme.list.itemSecondaryTextColor.withMultipliedAlpha(0.5),
                    background: card?.fill ?? theme.list.plainBackgroundColor
                )
                self.styleButton.backgroundColor = theme.rootController.navigationBar.segmentedBackgroundColor
                self.separator.backgroundColor = theme.list.itemPlainSeparatorColor
            }
            if let logo = model.logo {
                if isNewModel || self.appliedLogo !== logo {
                    let hadLogo = self.appliedLogo != nil
                    self.appliedLogo = logo
                    if animated && !hadLogo {
                        // In over the letters.
                        UIView.transition(with: self.iconView, duration: 0.25, options: [.transitionCrossDissolve], animations: {
                            self.iconView.image = logo
                        })
                    } else {
                        self.iconView.image = logo
                    }
                }
            } else if isNewModel || themeChanged || self.appliedLogo != nil {
                self.appliedLogo = nil
                self.iconView.image = newsMarketIcon(ticker: model.ticker, color: theme.list.itemAccentColor)
            }
            self.styleIconView.image = (model.style == .line ? newsMarketCandlesIcon : newsMarketLineIcon)?.withRenderingMode(.alwaysTemplate)
            self.styleIconView.tintColor = theme.list.itemPrimaryTextColor

            self.iconView.frame = CGRect(x: Layout.padding, y: Layout.top, width: Layout.iconSize, height: Layout.iconSize)
            let textLeft = self.iconView.frame.maxX + 10.0
            let textWidth = width - Layout.padding - textLeft
            let titleSize = self.title.update(
                transition: .immediate,
                component: AnyComponent(MultilineTextComponent(text: .plain(NSAttributedString(string: "$" + model.ticker, font: Font.semibold(17.0), textColor: theme.list.itemPrimaryTextColor)))),
                environment: {},
                containerSize: CGSize(width: textWidth, height: 100.0)
            )
            var subtitleText = "\(model.ticker) / USDT"
            if let exchange = model.exchange {
                subtitleText += " \u{00B7} \(exchange)"
            }
            let subtitleSize = self.subtitle.update(
                transition: .immediate,
                component: AnyComponent(MultilineTextComponent(text: .plain(NSAttributedString(string: subtitleText, font: Font.regular(14.0), textColor: theme.list.itemSecondaryTextColor)))),
                environment: {},
                containerSize: CGSize(width: textWidth, height: 100.0)
            )
            let textTop = self.iconView.frame.midY - floor((titleSize.height + subtitleSize.height) / 2.0)
            if let view = self.title.view {
                if view.superview == nil {
                    self.contentView.addSubview(view)
                }
                view.frame = CGRect(origin: CGPoint(x: textLeft, y: textTop), size: titleSize)
            }
            if let view = self.subtitle.view {
                if view.superview == nil {
                    self.contentView.addSubview(view)
                }
                view.frame = CGRect(origin: CGPoint(x: textLeft, y: textTop + titleSize.height), size: subtitleSize)
            }

            self.chartNode.frame = CGRect(x: 0.0, y: Layout.chartTop, width: width, height: Layout.chartHeight)
            let buttonFrame = CGRect(x: width - Layout.padding - Layout.controlsHeight, y: Layout.controlsTop, width: Layout.controlsHeight, height: Layout.controlsHeight)
            self.styleButton.bounds = CGRect(origin: CGPoint(), size: buttonFrame.size)
            self.styleButton.center = CGPoint(x: buttonFrame.midX, y: buttonFrame.midY)
            self.styleIconView.frame = CGRect(x: (Layout.controlsHeight - 20.0) / 2.0, y: (Layout.controlsHeight - 20.0) / 2.0, width: 20.0, height: 20.0)

            let periodsSize = self.periods.update(
                transition: animated ? .easeInOut(duration: 0.2) : .immediate,
                component: AnyComponent(SegmentControlComponent(
                    theme: theme,
                    items: NewsMarketPeriod.allCases.map { SegmentControlComponent.Item(id: AnyHashable($0.rawValue), title: $0.title) },
                    selectedId: AnyHashable(model.period.rawValue),
                    fillWidth: true,
                    action: { [weak model] id in
                        guard let raw = id.base as? Int, let period = NewsMarketPeriod(rawValue: raw) else {
                            return
                        }
                        UISelectionFeedbackGenerator().selectionChanged()
                        model?.select(period: period)
                    }
                )),
                environment: {},
                containerSize: CGSize(width: buttonFrame.minX - 12.0 - Layout.padding, height: Layout.controlsHeight)
            )
            if let view = self.periods.view {
                if view.superview == nil {
                    self.contentView.addSubview(view)
                }
                view.frame = CGRect(origin: CGPoint(x: Layout.padding, y: Layout.controlsTop + floor((Layout.controlsHeight - periodsSize.height) / 2.0)), size: periodsSize)
            }

            self.separator.frame = CGRect(x: 0.0, y: Layout.height - UIScreenPixel, width: width, height: UIScreenPixel)

            if self.appliedVersion != model.version || isNewModel {
                self.appliedVersion = model.version
                if isNewModel {
                    self.scrubIndex = nil
                }
                self.chartNode.setStyle(model.style, animated: animated)
                self.chartNode.setCandles(model.currentCandles.map { PriceCandle(time: $0.time, open: $0.open, high: $0.high, low: $0.low, close: $0.close) }, animated: animated)
                if isNewModel && !model.didPlayAppearance && !model.currentCandles.isEmpty {
                    model.didPlayAppearance = true
                    self.chartNode.prepareAppearance()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: { [weak self] in
                        self?.chartNode.playAppearance()
                    })
                }
            }
            self.updateTexts(animated: animated, width: width)
            return CGSize(width: availableSize.width, height: Layout.height + cardInset)
        }

        /// The price and its change since the period opened: now, or at the scrubbed candle with its date.
        private func updateTexts(animated: Bool, width: CGFloat? = nil) {
            guard let component = self.component else {
                return
            }
            let width = width ?? self.contentView.bounds.width
            let model = component.model
            let theme = component.theme
            let candles = model.currentCandles
            let scrubbed = self.scrubIndex.flatMap { candles.indices.contains($0) ? candles[$0] : nil }
            let price = scrubbed?.close ?? candles.last?.close
            let transition: ComponentTransition = animated ? .easeInOut(duration: 0.25) : .immediate
            let textWidth = width - Layout.padding * 2.0

            let priceText = price.map { newsMarketPriceText($0) } ?? "\u{2014}"
            let priceSize = self.price.update(
                transition: transition,
                component: AnyComponent(AnimatedTextComponent(
                    font: Font.with(size: 34.0, weight: .bold, traits: .monospacedNumbers),
                    color: theme.list.itemPrimaryTextColor,
                    items: [AnimatedTextComponent.Item(id: AnyHashable(0), content: .text(priceText))],
                    noDelay: true
                )),
                environment: {},
                containerSize: CGSize(width: textWidth, height: Layout.priceHeight)
            )
            if let view = self.price.view {
                if view.superview == nil {
                    self.contentView.addSubview(view)
                }
                view.frame = CGRect(origin: CGPoint(x: Layout.padding, y: Layout.priceTop + floor((Layout.priceHeight - priceSize.height) / 2.0)), size: priceSize)
            }

            let changeString = NSMutableAttributedString()
            if let price, let change = newsMarketChange(candles: candles, price: price) {
                let color = change.isUp ? UIColor(rgb: 0x34C759) : UIColor(rgb: 0xFF3B30)
                changeString.append(NSAttributedString(string: newsMarketChangeText(change, price: price), font: Font.with(size: 15.0, weight: .medium, traits: .monospacedNumbers), textColor: color))
                let caption = scrubbed.map { newsMarketDateText($0.time, period: model.period) } ?? newsMarketPeriodCaption(model.period)
                changeString.append(NSAttributedString(string: "  " + caption, font: Font.medium(15.0), textColor: theme.list.itemSecondaryTextColor))
            }
            let changeSize = self.change.update(
                transition: .immediate,
                component: AnyComponent(MultilineTextComponent(text: .plain(changeString), maximumNumberOfLines: 1)),
                environment: {},
                containerSize: CGSize(width: textWidth, height: Layout.changeHeight)
            )
            if let view = self.change.view {
                if view.superview == nil {
                    self.contentView.addSubview(view)
                }
                view.frame = CGRect(origin: CGPoint(x: Layout.padding, y: Layout.priceTop + Layout.priceHeight + 2.0), size: changeSize)
            }

            var candleText = ""
            if let candle = scrubbed ?? candles.last {
                let digits = newsMarketPriceDigits(candle.close)
                let values = [("O", candle.open), ("H", candle.high), ("L", candle.low), ("C", candle.close)]
                candleText = values.map { "\($0.0) \(newsMarketPriceText($0.1, digits: digits).dropFirst())" }.joined(separator: "  ")
            }
            let candleSize = self.candleLine.update(
                transition: .immediate,
                component: AnyComponent(MultilineTextComponent(text: .plain(NSAttributedString(string: candleText, font: Font.with(size: 13.0, weight: .medium, traits: .monospacedNumbers), textColor: theme.list.itemSecondaryTextColor)), maximumNumberOfLines: 1)),
                environment: {},
                containerSize: CGSize(width: textWidth, height: Layout.candleLineHeight)
            )
            if let view = self.candleLine.view {
                if view.superview == nil {
                    self.contentView.addSubview(view)
                }
                view.frame = CGRect(origin: CGPoint(x: Layout.padding, y: Layout.chartTop), size: candleSize)
                transition.setAlpha(view: view, alpha: model.style == .candles ? 1.0 : 0.0)
            }
        }
    }

    func makeView() -> View {
        return View(frame: CGRect())
    }

    func update(view: View, availableSize: CGSize, state: EmptyComponentState, environment: Environment<Empty>, transition: ComponentTransition) -> CGSize {
        return view.update(component: self, availableSize: availableSize)
    }
}

private func newsMarketPeriodCaption(_ period: NewsMarketPeriod) -> String {
    switch period {
    case .day:
        return "Past day"
    case .week:
        return "Past week"
    case .month:
        return "Past month"
    case .year:
        return "Past year"
    }
}

private let newsMarketShortDateFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.setLocalizedDateFormatFromTemplate("MMMd HH:mm")
    return formatter
}()

private let newsMarketLongDateFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.setLocalizedDateFormatFromTemplate("MMMd yyyy")
    return formatter
}()

/// A scrubbed candle's time: with the hour within a month, with the year beyond.
private func newsMarketDateText(_ time: Double, period: NewsMarketPeriod) -> String {
    let date = Date(timeIntervalSince1970: time)
    switch period {
    case .day, .week, .month:
        return newsMarketShortDateFormatter.string(from: date)
    case .year:
        return newsMarketLongDateFormatter.string(from: date)
    }
}

/// A logo's image, decoded for display (off the main thread), or nil for a body that is no image.
private func newsMarketDecodeLogo(_ data: Data) -> UIImage? {
    guard let image = UIImage(data: data) else {
        return nil
    }
    return image.preparingForDisplay() ?? image
}

/// The ticker's first letters on a disc of the accent colour: the card's icon while the coin's logo loads, and for a
/// coin without one.
private func newsMarketIcon(ticker: String, color: UIColor) -> UIImage? {
    let size = CGSize(width: 40.0, height: 40.0)
    return generateImage(size, rotatedContext: { size, context in
        context.clear(CGRect(origin: CGPoint(), size: size))
        context.setFillColor(color.cgColor)
        context.fillEllipse(in: CGRect(origin: CGPoint(), size: size))
        let letters = String(ticker.prefix(ticker.count > 3 ? 2 : 3))
        let font = Font.with(size: letters.count > 2 ? 13.0 : 16.0, weight: .bold)
        let string = NSAttributedString(string: letters, font: font, textColor: .white)
        let bounds = string.boundingRect(with: size, options: .usesLineFragmentOrigin, context: nil)
        UIGraphicsPushContext(context)
        string.draw(at: CGPoint(x: (size.width - bounds.width) / 2.0, y: (size.height - bounds.height) / 2.0))
        UIGraphicsPopContext()
    })
}

/// A rising zigzag: switches to the line.
private let newsMarketLineIcon: UIImage? = generateImage(CGSize(width: 20.0, height: 20.0), rotatedContext: { size, context in
    context.clear(CGRect(origin: CGPoint(), size: size))
    context.setStrokeColor(UIColor.black.cgColor)
    context.setLineWidth(1.8)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.move(to: CGPoint(x: 2.0, y: 15.0))
    context.addLine(to: CGPoint(x: 7.0, y: 9.0))
    context.addLine(to: CGPoint(x: 11.0, y: 12.5))
    context.addLine(to: CGPoint(x: 18.0, y: 4.5))
    context.strokePath()
})

/// Three candlesticks: switches to the candles.
private let newsMarketCandlesIcon: UIImage? = generateImage(CGSize(width: 20.0, height: 20.0), rotatedContext: { size, context in
    context.clear(CGRect(origin: CGPoint(), size: size))
    context.setFillColor(UIColor.black.cgColor)
    let candles: [(x: CGFloat, wick: (CGFloat, CGFloat), body: (CGFloat, CGFloat))] = [
        (4.0, (5.0, 17.0), (8.0, 14.0)),
        (10.0, (2.0, 14.0), (4.0, 11.0)),
        (16.0, (6.0, 18.0), (9.0, 15.5)),
    ]
    for candle in candles {
        context.fill(CGRect(x: candle.x - 0.75, y: candle.wick.0, width: 1.5, height: candle.wick.1 - candle.wick.0))
        let body = CGRect(x: candle.x - 2.25, y: candle.body.0, width: 4.5, height: candle.body.1 - candle.body.0)
        context.addPath(UIBezierPath(roundedRect: body, cornerRadius: 1.0).cgPath)
        context.fillPath()
    }
})
