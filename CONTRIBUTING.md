# Contributing to Diskeed

These rules apply to all contributors. Scope and behavior are in [docs/DESIGN.md](docs/DESIGN.md), structure in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), and commands in [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).

## Project

| Item | Value |
|---|---|
| Product | Diskeed, a native macOS disk tool |
| Targets | `Diskeed` (`Diskeed/`), `DiskeedFinderExtension` (`FinderExtension/`), `diskeed-cli` (`cli/`) |
| Library | `DiskeedCore` and its tests, in `Packages/DiskeedKit/` |
| Platform | macOS 14+ on Apple silicon, Swift 6 with complete concurrency checking |
| Languages | Interface: English (source), Simplified and Traditional Chinese. Code, comments and documents: English |
| Dependencies | Sparkle, for updates (pinned in `project.yml`). Otherwise system frameworks only |
| Distribution | Notarized DMG and zip on GitHub Releases (`make dist`, `make publish`). Updates through Sparkle |

## Identifiers and formats

- Never change the bundle identifiers (`com.gicek.diskeed`, `.finder`, `.cli`) or the URL scheme `diskeed`. Permissions and Finder requests depend on them.
- Never change `SUFeedURL` or `SPARKLE_PUBLIC_ED_KEY`. Both are built into every release, and installed copies would never see another update.
- Saved files and setting keys only gain optional fields. Never reorder `FolderSummary.Kind`.

## Build

- Build and run through the `Makefile`. Output belongs in the subfolders of `build/` and is not committed.
- Change `project.yml`, never the generated project, Info.plist files or entitlements. A new entitlement needs a stated reason there.
- Never commit certificates or `Config/*.local.xcconfig`.

## Code

- Decisions, estimates and diagnoses are testable functions in `DiskeedCore`. Only `Handoff` imports AppKit there. The app presents and schedules.
- `Diskeed/<Feature>/` holds a page's models and views, `Components/` shared controls, and `App/` launch, navigation and system integration.
- Scanning, copying and hardware reads never run on the main thread. Background analysis gives way to copies and stops before a disk is ejected.
- Mark a closure `@Sendable` when it is created in a `@MainActor` type but runs on a background queue. Otherwise it crashes at run time without a compiler warning.
- Treat IORegistry fields as optional. Leave out a missing value; never guess it.
- Log with `Logger` (subsystem `com.gicek.diskeed`), and never log paths as public. Only `diskeed-cli` uses `print`.

## Safety

- Copy, never move. Never change or delete a source file. Delete through Move to Trash, or permanently with Delete Immediately after a confirmation that names the items, their count and size, and says that it cannot be undone. Never delete a whole volume, the folders of macOS, the home folder or its standard folders, or a path that a copy or a verification uses.
- Write to a temporary file and rename it when complete. Never overwrite by default.
- Send nothing over the network. The only exception is the update check of Sparkle, which asks first, sends no system profile and can be turned off. Neither read nor show serial numbers.
- The Finder extension only collects paths. Requests must pass `CopyRequest.take`, so that a web page cannot start a copy or a deletion.

## Texts

- Write interface texts in English in the code: `LocalizedStringKey` in SwiftUI, `String(localized:)` elsewhere in the app, `localized` in `DiskeedCore`. Use `Text(verbatim:)` for text that needs no translation.
- Run `make strings` after changing a text, and add both Chinese translations. Use the terms of macOS in each language.
- Pass counts as `Int`, so that the catalog can hold singular and plural. Join texts with `Fmt.list` and `Fmt.labeled`, never with a fixed comma or colon.
- Never save or compare a localized text. Use a stable name instead. The findings of a recorded Finder copy are the one exception: they are kept as the texts that were shown.

## Interface

- Follow the [interface rules](docs/DESIGN.md#interface-rules). In particular, changing data must not move the layout.
- Label estimates, and show the numbers behind every diagnosis.

## Done

- `make check` passes without warnings. It covers format, tests, build and translations. New behavior in `DiskeedCore` has a test.
- Tests use temporary folders and their own pasteboard names, never real settings, history or user files.
- Interface changes are checked in a screenshot. Changes to the extension, permissions, hardware or copying go through the [manual checks](docs/DEVELOPMENT.md#testing). Say what was not tested.
- The documents match the code. Write them in English, describe the current state only, and leave out dates, history, plans and personal information. Release notes in `docs/release-notes/` are the exception: one folder per version, in every language of the interface.

## Commits

- Keep each commit focused. Use `<type>(<scope>): <summary>` in the imperative.
- When requirements are unclear, present options instead of guessing.
