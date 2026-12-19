load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")

# Read Later (Soneta 1.3): messages' text saved on the device from a chat's or a News post's menu, their list and the
# offline reader.
swift_library(
    name = "ReadLaterUI",
    module_name = "ReadLaterUI",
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
        "//submodules/AvatarNode",
        "//submodules/TelegramStringFormatting",
        "//submodules/UndoUI",
        "//submodules/TelegramUI/Components/ReadLater/ReadLaterModel",
    ],
    visibility = [
        "//visibility:public",
    ],
)
