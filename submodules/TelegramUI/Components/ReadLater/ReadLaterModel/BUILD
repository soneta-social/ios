load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library", "swift_test")

# Read Later's pure model: a saved message's text and styles, the list's order, the reader's place. Foundation only.
swift_library(
    name = "ReadLaterModel",
    module_name = "ReadLaterModel",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
    ],
    visibility = [
        "//visibility:public",
    ],
)

# Host (macOS) test.
# Run with `./build-input/bazel-9.2.0-darwin-arm64 test //submodules/TelegramUI/Components/ReadLater/ReadLaterModel:ReadLaterModelTests`.
swift_test(
    name = "ReadLaterModelTests",
    srcs = glob([
        "Tests/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        ":ReadLaterModel",
    ],
)
