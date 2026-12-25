load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")
load("@build_bazel_rules_apple//apple:ios.bzl", "ios_unit_test")
load("@build_bazel_rules_apple//apple/testing/default_runner:ios_test_runner.bzl", "ios_test_runner")

swift_library(
    name = "ClipsScreen",
    module_name = "ClipsScreen",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        "//submodules/TelegramUI/Components/News/NewsFeedComponents",
        "//submodules/TelegramUI/Components/News/NewsFeedSupport",
        "//submodules/AsyncDisplayKit",
        "//submodules/Display",
        "//submodules/SSignalKit/SwiftSignalKit",
        "//submodules/ComponentFlow",
        "//submodules/AccountContext",
        "//submodules/TelegramCore",
        "//submodules/TelegramPresentationData",
        "//submodules/TelegramAudio:TelegramAudio",
        "//submodules/ContextUI:ContextUI",
        "//submodules/UndoUI:UndoUI",
        "//submodules/AvatarNode:AvatarNode",
        "//submodules/AppBundle:AppBundle",
        "//submodules/MediaPlayer:UniversalMediaPlayer",
        "//submodules/TelegramUniversalVideoContent:TelegramUniversalVideoContent",
        "//submodules/TelegramUI/Components/GlassBackgroundComponent:GlassBackgroundComponent",
    ],
    visibility = [
        "//visibility:public",
    ],
)

swift_library(
    name = "ClipPolicyTestsLib",
    testonly = True,
    srcs = [
        "Sources/ClipPolicy.swift",
        "Tests/ClipPolicyTests.swift",
    ],
)

ios_test_runner(
    name = "ClipPolicyTestRunner",
    device_type = "iPhone 17",
    os_version = "26.5",
)

ios_unit_test(
    name = "ClipPolicyTests",
    minimum_os_version = "15.0",
    runner = ":ClipPolicyTestRunner",
    deps = [
        ":ClipPolicyTestsLib",
    ],
    visibility = [
        "//visibility:public",
    ],
)
