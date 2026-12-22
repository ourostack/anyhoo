<!-- ourostack:brand:start -->
<p align="center">
  <a href="https://github.com/ourostack"><img src="https://raw.githubusercontent.com/ourostack/.github/main/brand/headers/gatefold.webp" alt="Ouro on a tartan blanket beside a big storybook folded open into three panels and a small two-screen folding phone" width="100%"></a>
</p>
<!-- ourostack:brand:end -->

# Anyhoo

**Pick up on the very same line.** Anyhoo is a free reader for iPhone and iPad that keeps your place in every book, on whichever screen you pick up next, and it is built for every posture of iPhone Duo.

<p align="center">
  <img src="docs/shots/01-shelf.webp" alt="Your shelf, in your pocket: the Anyhoo library, covers and all, with your place in each book" width="28%">
  <img src="docs/shots/02-very-line.webp" alt="Pick up on the very line: a book opened on the exact line you left off, underlined" width="28%">
  <img src="docs/shots/05-midnight.webp" alt="Light by day, ink by night: the true-black Midnight page" width="28%">
</p>

[Website](https://ouroboros.bot/anyhoo/) · [Privacy](https://ouroboros.bot/anyhoo/privacy/) · [Support](https://ouroboros.bot/anyhoo/support/) · [More from Ouro](https://github.com/ourostack)

- **Your place, wherever you read.** Your iPhone and iPad keep it through a folder of your own in iCloud Drive.
- **Works with PocketBook.** Your place, highlights, notes and bookmarks sync both ways with your e-reader, down to the line.
- **Books from anywhere.** Files, any OPDS catalog, Project Gutenberg and Standard Ebooks.
- **A real gatefold.** On iPhone Duo it reads folded, flat as a two-page spread, or half-open on the table.
- **Free, for good.** No ads, no subscriptions, no tracking.

**Status:** TestFlight beta, by invite. Not on the App Store yet; ask for an invite by [opening an issue](https://github.com/ourostack/anyhoo/issues/new).

**Build it:** with Xcode 27 (the iOS 27 SDK) and [XcodeGen](https://github.com/yonaskolb/XcodeGen). It runs in Simulator as is; for a device, set your own team in `project.yml` (`DEVELOPMENT_TEAM`).

```sh
brew install xcodegen
xcodebuild -downloadComponent MetalToolchain
xcodegen generate && open Gatefold.xcodeproj
```

Not affiliated with or endorsed by PocketBook International SA.
