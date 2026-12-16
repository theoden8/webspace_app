<div align="center">

<img src="assets/featureGraphic.jpg" alt="WebSpace Feature Graphic" width="100%"/>

---

[![Release](https://img.shields.io/github/v/release/theoden8/webspace_app)](https://github.com/theoden8/webspace_app/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/theoden8/webspace_app/total)](https://github.com/theoden8/webspace_app/releases)
[![Build and Test](https://github.com/theoden8/webspace_app/actions/workflows/build-and-test.yml/badge.svg)](https://github.com/theoden8/webspace_app/actions/workflows/build-and-test.yml)
<a href="https://github.com/sponsors/theoden8"><img src="https://img.shields.io/badge/Sponsor-theoden8-ff69b4" alt="Sponsor theoden8"></a>

<a href="https://f-droid.org/packages/org.codeberg.theoden8.webspace"><img src="https://f-droid.org/badge/get-it-on.png" alt="Get it on F-Droid" height="80" align="middle"></a>
<a href="https://apps.apple.com/app/webspace-app/id6758049523"><img src="https://developer.apple.com/assets/elements/badges/download-on-the-app-store.svg" alt="Download on the App Store" width="170" align="middle"></a>
&nbsp;&nbsp;
<a href="https://play.google.com/store/apps/details?id=org.codeberg.theoden8.webspace"><img src="https://upload.wikimedia.org/wikipedia/commons/7/78/Google_Play_Store_badge_EN.svg" alt="Get it on Google Play" height="68" align="middle"></a>

</div>

## Overview

WebSpace is a mobile and desktop app that brings all your favorite websites and web apps together in one organized, streamlined interface.

<p align="center">
  <img src="fastlane/metadata/android/en-US/images/phoneScreenshots/1.jpg" width="23%" alt="Bring your favourite webapps to your phone"/>
  <img src="fastlane/metadata/android/en-US/images/phoneScreenshots/2.jpg" width="23%" alt="Organize by webspace"/>
  <img src="fastlane/metadata/android/en-US/images/phoneScreenshots/3.jpg" width="23%" alt="Extended privacy controls"/>
  <img src="fastlane/metadata/android/en-US/images/phoneScreenshots/4.jpg" width="23%" alt="Your rules, your webspace"/>
</p>

**Features**

- 🗂️ All your web apps in one place, sorted your way
- 👥 Several accounts on the same site, signed in side by side
- 🛡️ Fewer ads, and trackers can't follow you from site to site
- 📲 Your setup moves to a new device in one go

## Installation

### macOS (Homebrew)

```bash
brew install --cask webspace
```

The cask installs the notarized `.dmg` from the [latest release](https://github.com/theoden8/webspace_app/releases/latest). The Mac App Store build is linked above.

### Linux (Snap)

```bash
sudo snap install webspace-app
```

[![Get it from the Snap Store](https://snapcraft.io/static/images/badges/en/snap-store-black.svg)](https://snapcraft.io/webspace-app)

Without a Secret portal on the desktop, connect the keyring plug once so saved secrets persist:

```bash
sudo snap connect webspace-app:password-manager-service
```

## Development

### Prerequisites
- [FVM](https://fvm.app/) (Flutter Version Manager)
- Xcode (for iOS/macOS)
- Android SDK (for Android)

### Setup
```bash
git clone https://github.com/theoden8/webspace_app
cd webspace_app

# Install Flutter version via FVM
fvm install

# Get dependencies
fvm flutter pub get
```

## Platform Support

| Platform | Status | Purpose |
|----------|--------|---------|
| iOS | ✅ Supported | Target |
| Android | ✅ Supported | Target: phones, tablets, desktop windows, TV |
| macOS | ✅ Supported | Target |
| Linux | ✅ Supported | Target |

## License

- Code: [MIT](LICENSE), Copyright (c) 2023 Kirill Rodriguez.
- Assets (`assets/`): [CC BY-NC-SA 4.0](assets/LICENSE), Copyright (c) Polina Levchenko.
- Third-party, including adblock-rust, EasyList, Hagezi and ClearURLs: attribution in the app under Settings → Licenses; details in the [legal spec](openspec/specs/legal/spec.md).
