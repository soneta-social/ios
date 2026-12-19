load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")

# Soneta's profile Wall setup: creating, linking and unlinking the public group a bio names as its Wall.
swift_library(
    name = "ProfileWallUI",
    module_name = "ProfileWallUI",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        "//submodules/AsyncDisplayKit",
        "//submodules/Display",
        "//submodules/SSignalKit/SwiftSignalKit",
        "//submodules/TelegramCore",
        "//submodules/TelegramPresentationData",
        "//submodules/AccountContext",
        "//submodules/ItemListUI",
        "//submodules/PresentationDataUtils",
        "//submodules/UndoUI",
        "//submodules/OverlayStatusController",
        "//submodules/TelegramUI/Components/ProfileWall/ProfileWallModel",
    ],
    visibility = [
        "//visibility:public",
    ],
)
