# Contributing to Freefall

Thanks for helping out! Bug reports, ideas and pull requests are all welcome.

## Getting set up

1. Install Xcode 16 or later.
2. Clone the repo, then run `swift build` and `swift test`.
3. Build the app with `scripts/build-app.sh` and run `open dist/Freefall.app`.

While developing, you can run the binary from a terminal with `ANTHROPIC_API_KEY` set. macOS then attributes permissions to your terminal app instead of Freefall, which is convenient for quick iteration.

## Guidelines

- **Keep logic testable.** Anything that doesn't need AppKit, CoreGraphics events, ScreenCaptureKit or the network belongs in `FreefallCore` and needs a unit test.
- **Keep the conversation history append-only.** Never edit or delete earlier messages in `Conversation`; the model checks that its earlier reasoning still matches the history. See the comment in `Conversation.swift`.
- **Don't weaken the safety gate** (confirmations, protected apps, the kill switch) without discussing it in an issue first.
- **Latency matters.** If a change adds time to the turn loop, mention it in the PR along with the before and after numbers from the menu-bar timing line.
- Match the existing style and keep pull requests focused.

## Reporting bugs

Open an issue with your macOS version, what you said, what Freefall did, and the timing line from the menu if it's relevant. Please don't include screenshots that contain personal information.

## Security issues

Please don't open a public issue. See [SECURITY.md](SECURITY.md).
