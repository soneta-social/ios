import Foundation

// A cashtag's market card in News search (after FeedPrototype's `$GRAM` card): the pure parts. The candles come from
// Bybit's public spot API (no key), Binance's public market data if Bybit fails; Telegram's API has no market data.
// The coin's logo comes from Binance's static CDN, CoinGecko's public search if Binance has none.

/// The ticker a search query names when it is a cashtag: "$TON" or "$ton" → "TON". A cashtag is "$" and 2 to 10
/// letters or digits, starting with a letter (Telegram's cashtags are up to 8; the exchanges' symbols up to 10).
public func newsCashtagTicker(_ query: String) -> String? {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("$") else {
        return nil
    }
    let ticker = trimmed.dropFirst().uppercased()
    guard (2 ... 10).contains(ticker.count), let first = ticker.unicodeScalars.first, ("A" ... "Z").contains(first) else {
        return nil
    }
    for scalar in ticker.unicodeScalars {
        guard ("A" ... "Z").contains(scalar) || ("0" ... "9").contains(scalar) else {
            return nil
        }
    }
    return ticker
}

/// Quoted in these: a ticker that is one of them has no market of its own here.
public let newsMarketQuoteTickers: Set<String> = ["USDT", "USDC", "USD"]

/// The spot pair a ticker trades as, against USDT.
public func newsMarketSymbol(ticker: String) -> String? {
    guard !newsMarketQuoteTickers.contains(ticker) else {
        return nil
    }
    return ticker + "USDT"
}

/// One interval of trading: the price at its start, its extremes and its last price.
public struct NewsMarketCandle: Equatable {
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
}

/// The periods the card switches between.
public enum NewsMarketPeriod: Int, CaseIterable {
    case day
    case week
    case month
    case year

    public var title: String {
        switch self {
        case .day:
            return "1D"
        case .week:
            return "1W"
        case .month:
            return "1M"
        case .year:
            return "1Y"
        }
    }

    /// 7–8 pt per candle on a phone's card, as the prototype measured: thinner, the candles read as specks.
    public var candleCount: Int {
        switch self {
        case .day:
            return 48
        case .week:
            return 42
        case .month:
            return 60
        case .year:
            return 52
        }
    }

    /// Bybit's kline interval for the period.
    public var bybitInterval: String {
        switch self {
        case .day:
            return "30"
        case .week:
            return "240"
        case .month:
            return "720"
        case .year:
            return "W"
        }
    }

    /// Binance's kline interval for the period.
    public var binanceInterval: String {
        switch self {
        case .day:
            return "30m"
        case .week:
            return "4h"
        case .month:
            return "12h"
        case .year:
            return "1w"
        }
    }
}

public func newsBybitKlineUrl(symbol: String, period: NewsMarketPeriod) -> String {
    return "https://api.bybit.com/v5/market/kline?category=spot&symbol=\(symbol)&interval=\(period.bybitInterval)&limit=\(period.candleCount)"
}

public func newsBinanceKlineUrl(symbol: String, period: NewsMarketPeriod) -> String {
    return "https://data-api.binance.vision/api/v3/klines?symbol=\(symbol)&interval=\(period.binanceInterval)&limit=\(period.candleCount)"
}

/// Bybit's `/v5/market/kline` answer: `result.list` of `[start ms, open, high, low, close, volume, turnover]` strings,
/// newest first. Oldest first here; nil for an error (`retCode` not 0, an unknown symbol) or no candles.
public func newsParseBybitCandles(_ data: Data) -> [NewsMarketCandle]? {
    guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
        return nil
    }
    if let code = object["retCode"] as? NSNumber, code.intValue != 0 {
        return nil
    }
    guard let result = object["result"] as? [String: Any], let list = result["list"] as? [[Any]] else {
        return nil
    }
    let candles: [NewsMarketCandle] = list.reversed().compactMap { row in
        let values = row.map(newsMarketNumber)
        guard values.count >= 5, let time = values[0], let open = values[1], let high = values[2], let low = values[3], let close = values[4] else {
            return nil
        }
        return NewsMarketCandle(time: time / 1000.0, open: open, high: high, low: low, close: close)
    }
    return candles.isEmpty ? nil : candles
}

/// Binance's `/api/v3/klines` answer: rows of `[open time ms, open, high, low, close, …]`, the prices as strings,
/// oldest first. Nil for an error object or no candles.
public func newsParseBinanceCandles(_ data: Data) -> [NewsMarketCandle]? {
    guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[Any]] else {
        return nil
    }
    let candles: [NewsMarketCandle] = rows.compactMap { row in
        let values = row.map(newsMarketNumber)
        guard values.count >= 5, let time = values[0], let open = values[1], let high = values[2], let low = values[3], let close = values[4] else {
            return nil
        }
        return NewsMarketCandle(time: time / 1000.0, open: open, high: high, low: low, close: close)
    }
    return candles.isEmpty ? nil : candles
}

/// The coin's logo on Binance's static CDN, by ticker (a round PNG, 96 or 192 px): "BTC" → `…/logos/BTC.png`. A
/// ticker it has no logo for answers 403.
public func newsBinanceLogoUrl(ticker: String) -> String {
    return "https://bin.bnbstatic.com/static/assets/logos/\(ticker).png"
}

/// CoinGecko's public search (no key; a few requests a minute per address), where the logo is looked up when Binance
/// has none.
public func newsCoinGeckoSearchUrl(ticker: String) -> String {
    return "https://api.coingecko.com/api/v3/search?query=\(ticker)"
}

/// A coin ranked below this that shares a ticker the exchanges trade is more likely another coin than the traded one.
public let newsCoinGeckoLogoMaxRank = 2000

/// The ticker's logo in CoinGecko's `/search` answer (`coins`: `symbol`, `market_cap_rank`, `large`, `thumb`): of the
/// coins whose symbol is the ticker, the best ranked, within `newsCoinGeckoLogoMaxRank`; unranked coins are not taken.
/// Its `large` image, else its `thumb`.
public func newsParseCoinGeckoLogoUrl(_ data: Data, ticker: String) -> String? {
    guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let coins = object["coins"] as? [[String: Any]] else {
        return nil
    }
    var best: (rank: Int, url: String)?
    for coin in coins {
        guard let symbol = coin["symbol"] as? String, symbol.uppercased() == ticker.uppercased() else {
            continue
        }
        guard let rank = (coin["market_cap_rank"] as? NSNumber)?.intValue, rank > 0, rank <= newsCoinGeckoLogoMaxRank else {
            continue
        }
        guard let url = ((coin["large"] as? String) ?? (coin["thumb"] as? String)), url.hasPrefix("https://") else {
            continue
        }
        if best.map({ rank < $0.rank }) ?? true {
            best = (rank, url)
        }
    }
    return best?.url
}

private func newsMarketNumber(_ value: Any) -> Double? {
    if let string = value as? String {
        return Double(string)
    }
    if let number = value as? NSNumber {
        return number.doubleValue
    }
    return nil
}

/// The change over the candles shown, or up to a scrubbed candle: from the first candle's open to `price`.
public struct NewsMarketChange: Equatable {
    public var delta: Double
    public var percent: Double

    public init(delta: Double, percent: Double) {
        self.delta = delta
        self.percent = percent
    }

    public var isUp: Bool {
        return self.delta >= 0.0
    }
}

public func newsMarketChange(candles: [NewsMarketCandle], price: Double) -> NewsMarketChange? {
    guard let open = candles.first?.open, open > 0.0 else {
        return nil
    }
    let delta = price - open
    return NewsMarketChange(delta: delta, percent: delta / open * 100.0)
}

/// How many decimals a price shows: two from $10, four from $0.01 (the moves of a coin under $10 are in the fourth),
/// and enough below that to show four significant digits, up to ten.
public func newsMarketPriceDigits(_ value: Double) -> Int {
    let value = abs(value)
    if value >= 10.0 || value == 0.0 {
        return 2
    }
    if value >= 0.01 {
        return 4
    }
    let leadingZeros = Int(floor(-log10(value)))
    return min(10, leadingZeros + 4)
}

/// "$1.1153", "$97,412.50", "$0.00001234": grouped thousands, `digits` decimals (by default `newsMarketPriceDigits`).
public func newsMarketPriceText(_ value: Double, digits: Int? = nil) -> String {
    let formatter = NumberFormatter()
    formatter.numberStyle = .decimal
    formatter.locale = Locale(identifier: "en_US")
    let digits = digits ?? newsMarketPriceDigits(value)
    formatter.minimumFractionDigits = digits
    formatter.maximumFractionDigits = digits
    return "$" + (formatter.string(from: NSNumber(value: value)) ?? String(value))
}

/// "+$0.0120 (+1.05%)", "−$3.20 (−0.41%)": the sign is a real minus, the amount in the price's decimals.
public func newsMarketChangeText(_ change: NewsMarketChange, price: Double) -> String {
    let sign = change.isUp ? "+" : "\u{2212}"
    let percent = String(format: "%.2f", abs(change.percent))
    return "\(sign)\(newsMarketPriceText(abs(change.delta), digits: newsMarketPriceDigits(price))) (\(sign)\(percent)%)"
}
