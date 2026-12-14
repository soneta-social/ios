import XCTest
import NewsFeedSupport

final class NewsMarketTests: XCTestCase {
    func testCashtagTickers() {
        XCTAssertEqual(newsCashtagTicker("$TON"), "TON")
        XCTAssertEqual(newsCashtagTicker(" $btc "), "BTC")
        XCTAssertEqual(newsCashtagTicker("$1INCH"), nil)
        XCTAssertEqual(newsCashtagTicker("$A"), nil)
        XCTAssertEqual(newsCashtagTicker("$ABCDEFGHIJK"), nil)
        XCTAssertEqual(newsCashtagTicker("$TON news"), nil)
        XCTAssertEqual(newsCashtagTicker("TON"), nil)
        XCTAssertEqual(newsCashtagTicker("#TON"), nil)
        XCTAssertEqual(newsCashtagTicker("$ТОН"), nil)
    }

    func testQuoteCurrenciesHaveNoMarket() {
        XCTAssertEqual(newsMarketSymbol(ticker: "TON"), "TONUSDT")
        XCTAssertNil(newsMarketSymbol(ticker: "USDT"))
        XCTAssertNil(newsMarketSymbol(ticker: "USD"))
    }

    func testBybitCandlesAreOldestFirst() {
        let json = """
        {"retCode":0,"retMsg":"OK","result":{"symbol":"TONUSDT","category":"spot","list":[
        ["1765700000000","1.20","1.25","1.18","1.22","100","120"],
        ["1765698200000","1.10","1.21","1.09","1.20","100","120"]]}}
        """
        let candles = newsParseBybitCandles(Data(json.utf8))
        XCTAssertEqual(candles, [
            NewsMarketCandle(time: 1765698200, open: 1.10, high: 1.21, low: 1.09, close: 1.20),
            NewsMarketCandle(time: 1765700000, open: 1.20, high: 1.25, low: 1.18, close: 1.22)
        ])
    }

    func testBybitErrorsAndEmptyAnswersHaveNoCandles() {
        XCTAssertNil(newsParseBybitCandles(Data(#"{"retCode":10001,"retMsg":"Not supported symbols","result":{}}"#.utf8)))
        XCTAssertNil(newsParseBybitCandles(Data(#"{"retCode":0,"result":{"list":[]}}"#.utf8)))
        XCTAssertNil(newsParseBybitCandles(Data("not json".utf8)))
    }

    func testBinanceCandles() {
        let json = #"[[1765698200000,"1.10","1.21","1.09","1.20","5",1765700000000,"6",1,"1","1","0"]]"#
        XCTAssertEqual(newsParseBinanceCandles(Data(json.utf8)), [NewsMarketCandle(time: 1765698200, open: 1.10, high: 1.21, low: 1.09, close: 1.20)])
        XCTAssertNil(newsParseBinanceCandles(Data(#"{"code":-1121,"msg":"Invalid symbol."}"#.utf8)))
    }

    func testChangeIsFromTheFirstOpen() {
        let candles = [NewsMarketCandle(time: 0, open: 2.0, high: 2.0, low: 2.0, close: 2.0), NewsMarketCandle(time: 1, open: 2.0, high: 3.0, low: 2.0, close: 2.5)]
        let change = newsMarketChange(candles: candles, price: 2.5)
        XCTAssertEqual(change?.delta, 0.5)
        XCTAssertEqual(change?.percent, 25.0)
        XCTAssertNil(newsMarketChange(candles: [], price: 1.0))
    }

    func testPriceText() {
        XCTAssertEqual(newsMarketPriceText(97412.5), "$97,412.50")
        XCTAssertEqual(newsMarketPriceText(1.11534), "$1.1153")
        XCTAssertEqual(newsMarketPriceText(0.00001234), "$0.00001234")
        XCTAssertEqual(newsMarketChangeText(NewsMarketChange(delta: -0.075, percent: -6.32), price: 1.112), "\u{2212}$0.0750 (\u{2212}6.32%)")
        XCTAssertEqual(newsMarketChangeText(NewsMarketChange(delta: 3.2, percent: 0.41), price: 780.0), "+$3.20 (+0.41%)")
    }
}
