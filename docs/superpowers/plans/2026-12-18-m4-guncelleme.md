# ATLAS 2.0 · Kilometre Taşı 4: Kendini güncelleme — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:executing-plans.

**Goal:** No more manual downloads: every build on `main` becomes a GitHub Release, and ATLAS finds it, asks, downloads, replaces itself and relaunches.

**Architecture:** CI stamps `CFBundleVersion = 1000 + GITHUB_RUN_NUMBER` and, on `main`, publishes a release tagged `b<build>` with `ATLAS.zip` (user approved; repo is public). `AtlasCore.UpdateCheck` parses `GET https://api.github.com/repos/ismetdenizkatar-source/atlas/releases/latest` and decides (tested on Linux). macOS `Updater` checks at launch, every 6 h and from the menu; on "Güncelle" downloads, unzips with `ditto`, verifies the bundle id, and a detached `/bin/sh` swaps the app after ATLAS quits and reopens it.

**Global constraints:** version `2.0.0-m4`; tag pattern `^b(\d+)$`; asset name `ATLAS.zip`; bundle id must be `com.bruperlabs.atlas`; the user is always asked before installing; failures show a Turkish BİLGİ line and leave the current app untouched.

**Review focus:** release without the asset → no offer; GitHub rate limit / offline → silent at launch, message only when checked from the menu; downloaded bundle with another id → refused; app running from a read-only place → Turkish error, nothing deleted.

### Task 1: `UpdateCheck` (AtlasCore) — `parse(_ data: Data) -> Release?` (`build: Int`, `title: String`, `zipURL: URL`, `notes: String`), `isNewer(_ release: Release, than currentBuild: String) -> Bool`. Tests: parse ok, bad tag → nil, missing asset → nil, newer/equal/older, non-numeric current → treated as 0.
### Task 2: CI — stamp build number, run app job on `main` pushes too, `gh release create b<build>` with `ATLAS.zip` on `main` (permissions: contents: write).
### Task 3: macOS `Updater` + menu item "Güncellemeleri Denetle…" + launch/6 h checks.
