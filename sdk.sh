# Sets SDK for the other scripts. SwiftUI in the macOS 27 SDK can only be built with full Xcode,
# so with just the command line tools, use the macOS 26 SDK that comes with them.
SDK=$(xcrun --sdk macosx --show-sdk-path)
older=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk
case "$(xcode-select -p)" in */CommandLineTools) [ -d "$older" ] && SDK=$older ;; esac
