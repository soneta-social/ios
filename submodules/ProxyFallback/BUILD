load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library", "swift_test")

# The proxy list a first launch falls back to before it can download one: bundled at the app's root
# (Telegram/BUILD, the Lib target's data). Release builds refresh it from the proxy-list branch first.
filegroup(
    name = "ProxyFallbackResources",
    srcs = ["Resources/soneta_proxies.txt"],
    visibility = ["//visibility:public"],
)

# The list's parsing and ordering and the strings: Foundation only, so they run in host tests.
swift_library(
    name = "ProxyFallbackCore",
    module_name = "ProxyFallbackCore",
    srcs = glob([
        "Sources/Core/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    visibility = [
        "//visibility:public",
    ],
)

swift_library(
    name = "ProxyFallback",
    module_name = "ProxyFallback",
    srcs = glob([
        "Sources/ProxyFallback/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        ":ProxyFallbackCore",
        "//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
        "//submodules/TelegramCore:TelegramCore",
        "//submodules/TelegramUIPreferences:TelegramUIPreferences",
    ],
    visibility = [
        "//visibility:public",
    ],
)

# Host (macOS) test of the core.
# Run with `./build-input/bazel-9.2.0-darwin-arm64 test //submodules/ProxyFallback:ProxyFallbackCoreTests`.
swift_test(
    name = "ProxyFallbackCoreTests",
    srcs = glob([
        "Tests/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    data = [
        ":ProxyFallbackResources",
    ],
    deps = [
        ":ProxyFallbackCore",
    ],
)
