# Developing Helmr

Requirements: Xcode with Swift 6.2 or later (Xcode 26 or later), XcodeGen (`brew install xcodegen`), an Apple silicon Mac.

One-time: create `Local.xcconfig` in the repo root with `DEVELOPMENT_TEAM = <your team id>`.
It is untracked. Without it, add `CODE_SIGN_IDENTITY=-` to the `xcodebuild` command.

    # core tests
    swift test --package-path Packages/HelmrCore

    # launchd integration tests (start and stop a throwaway sleep service)
    HELMR_LAUNCHD_TESTS=1 swift test --package-path Packages/HelmrCore --filter LaunchAgentService

    # Keychain test (writes and deletes one throwaway item in the login keychain)
    HELMR_KEYCHAIN_TESTS=1 swift test --package-path Packages/HelmrCore --filter keychainTokenStore

    # app
    xcodegen generate
    xcodebuild -project Helmr.xcodeproj -scheme Helmr -configuration Debug -derivedDataPath build build
    open build/Build/Products/Debug/Helmr.app

    # launch check: builds everything, shows no window, exits 0 after two seconds
    build/Build/Products/Debug/Helmr.app/Contents/MacOS/Helmr --smoke

    # every panel state side by side, in a window (Debug builds only)
    open build/Build/Products/Debug/Helmr.app --args --gallery

    # the same gallery rendered to PNG files, light and dark, without launching the app
    HELMR_GALLERY_DIR="$PWD/.worktrees/_bench/gallery" swift test --package-path Packages/HelmrCore --filter rendersTheGallery

Run one test command at a time. Never point a test at a real runner folder.
