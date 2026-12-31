# Fableglass

A native iPhone app for browsing, viewing, importing, and converting photos and videos from camera SD cards, initially designed around the Canon EOS R100. Its twenty-two visual worlds give the entire app a distinct atmosphere. Media stays on your device: no account, server, analytics, or third-party code.

## Version 2.3, build 8 (release candidate)

A complete audit, and a fix for icons that the app reported wrongly. See [RELEASE-2.3.md](RELEASE-2.3.md) for the IPA and the test results.

## Since version 2.0

The app and Xcode project are now named **Fableglass**. Earlier versions were called Darkslide. The app's bundle identifier and on-device storage folder remain unchanged so an existing installation can retain its library.

This is the branch `fableglass-2.3-hotfix`. `main` and the earlier release branches have not been changed.

## Build an unsigned iPhone IPA

1. Put the project archive at the top of the branch as **`Fableglass.zip`**. Keep it zipped.
2. GitHub Actions builds and checks the IPA, and runs the tests beside it. The IPA doesn't wait for the tests, so look at their results too.
3. On the run's page, download the artifact named after the version and build.

The IPA is unsigned and cannot be installed directly. It must be signed with a valid Apple development identity and matching provisioning profile. Keep certificates, provisioning profiles, and private keys out of the repository.

## Checking Home Screen icons

`home-screen.yml` changes worlds in a simulator and looks at the icon on its Home Screen. It takes about 40 minutes of Mac time, so it only runs when a commit that changes the archive has `[home-screen]` in its message. Ordinary builds skip it at no cost.

## Installing over Darkslide

Keep the exact bundle identifier used by the existing Darkslide app. The current project placeholder is `com.example.darkslide`; change it only if your previous installed app used a different identifier. Do not delete the old app before installing the signed Fableglass build, or its local library may be lost.

## Privacy

The app is designed for local, offline-first media handling. Do not commit camera media, private keys, signing certificates, provisioning profiles, or credentials.
