load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")

# The price chart of a cashtag's market card in News search: OHLC candles as a line or candlesticks, period changes
# morphing, a finger scrubbing. From FeedPrototype (github.com/IlyaGrshin/FeedPrototype, Packages/PriceChart, commit
# 535d3c1), GPL-2.0 like this project.
swift_library(
    name = "NewsPriceChart",
    module_name = "NewsPriceChart",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        "//submodules/AsyncDisplayKit",
        "//submodules/Display",
    ],
    visibility = [
        "//visibility:public",
    ],
)
