load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library", "swift_test")

# The profile Wall's pure rules: the bio's "Wall: t.me/…" link and a new group's address. Foundation only.
swift_library(
    name = "ProfileWallModel",
    module_name = "ProfileWallModel",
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
# Run with `./build-input/bazel-9.2.0-darwin-arm64 test //submodules/TelegramUI/Components/ProfileWall/ProfileWallModel:ProfileWallModelTests`.
swift_test(
    name = "ProfileWallModelTests",
    srcs = glob([
        "Tests/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        ":ProfileWallModel",
    ],
)
