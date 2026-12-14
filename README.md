# Flip a Coin

A tiny SwiftUI iPhone app. Tap anywhere and a coin flips in 3D and lands on heads or tails at random.
Two modes: Decide (tap to flip) and Guess (call it, build a streak, Game Center + CloudKit high scores by zip code, country and world). iOS 17+, iPhone only, portrait.

- `FlipACoin/` – app source (`HighScores.swift` has Game Center, CloudKit and location code) and the app icon
- `FlipACoin.xcodeproj` – Xcode project (open on a Mac with Xcode 26 or newer)
- `.github/workflows/testflight.yml` – builds on a free GitHub-hosted Mac and uploads to TestFlight (no Mac needed)
- `docs/` – support page and privacy policy, served with GitHub Pages
- `appstore/` – ready-made App Store screenshots and listing text
