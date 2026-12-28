# Darkslide

A native iPhone app for browsing, viewing, importing, and converting photos and videos from camera SD cards, initially designed around the Canon EOS R100.

## Project source

The original Xcode project is supplied as `Darkslide.zip`. Upload that archive to the repository root (do not extract it in the browser). The cloud workflow at `.github/workflows/build.yml` validates and unpacks it, runs the platform-independent Swift tests, builds and tests the iOS app on an iPhone simulator, captures a launch screenshot, and produces an unsigned iPhone IPA.

The archive should contain the top-level `Darkslide/` folder with `Darkslide.xcodeproj`, `Packages/CameraCore`, `Darkslide/`, `DarkslideTests/`, and `docs/`.

## Build status

The project has not yet been compiled or run in Xcode on a physical iPhone. A successful GitHub Actions run will establish cloud compilation and simulator test results; it will not establish SD-card hardware compatibility or physical-device installation.

## Install limitation

The workflow produces an **unsigned** IPA. iOS will not install it until it is signed with a valid Apple development identity and provisioning profile. TestFlight distribution requires Apple Developer Program membership. The unsigned build is a compilation artifact, not an installable app.

## Privacy

The app is designed for local, offline-first media handling. Do not add camera media, private keys, signing certificates, provisioning profiles, or credentials to this repository. Keep signing material in GitHub Actions secrets if signing is configured later.
