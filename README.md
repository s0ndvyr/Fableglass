# Fableglass

A native iPhone app for browsing, viewing, importing, and converting photos and videos from camera SD cards, initially designed around the Canon EOS R100. Its twenty-two visual worlds give the entire app a distinct atmosphere. Media stays on your device: no account, server, analytics, or third-party code.

## Version 2.1

Home Screen icons that follow the world, and a refinement of all twenty-two worlds. See `docs/STATUS.md` and `CHANGELOG.md` inside the archive.

## Since version 2.0

The app and Xcode project are now named **Fableglass**. Earlier versions were called Darkslide. The app's bundle identifier and on-device storage folder remain unchanged so an existing installation can retain its library.

The active development branch is `fableglass-2.0`. The legacy `main` branch has not been changed.

## Build an unsigned iPhone IPA

1. Switch to the `fableglass-2.0` branch.
2. Upload the project archive to the repository root as **`Fableglass.zip`**. Keep it zipped; do not extract it in the GitHub editor.
3. The GitHub Actions workflow validates the archive, runs the Swift engine tests, builds and tests the app on an iPhone simulator, captures a launch screenshot, and creates `Fableglass-unsigned.ipa`.
4. Open **Actions**, select the latest **Fableglass cloud build**, and download the `fableglass-build` artifact.

The IPA is unsigned and cannot be installed directly. It must be signed with a valid Apple development identity and matching provisioning profile. Keep certificates, provisioning profiles, and private keys out of the repository.

## Checking Home Screen icons

`home-screen.yml` changes worlds in a simulator and looks at the icon on its Home Screen. It takes about 40 minutes of Mac time, so it only runs when a commit that changes the archive has `[home-screen]` in its message. Ordinary builds skip it at no cost.

## Installing over Darkslide

Keep the exact bundle identifier used by the existing Darkslide app. The current project placeholder is `com.example.darkslide`; change it only if your previous installed app used a different identifier. Do not delete the old app before installing the signed Fableglass build, or its local library may be lost.

## Privacy

The app is designed for local, offline-first media handling. Do not commit camera media, private keys, signing certificates, provisioning profiles, or credentials.
