# Architecture

How Diskeed is built, what each part guarantees, and which system interfaces it relies on. Behavior is described in [DESIGN.md](DESIGN.md).

## Structure

```text
DiskeedFinderExtension ──request──▶ Diskeed        diskeed-cli
 (sandboxed)                       (SwiftUI app)        │
                                        └──────┬────────┘
                                               ▼
                                         DiskeedCore
              Transfer · Finder · Space · Hardware · Benchmark · Support
```

| Part | Location | Role |
|---|---|---|
| `DiskeedCore` | `Packages/DiskeedKit/` | Copying, estimates, diagnosis, scanning, hardware and benchmarks. No interface |
| `Diskeed` | `Diskeed/` | Presents state and schedules work. One folder per feature, shared controls in `Components/` |
| `DiskeedFinderExtension` | `FinderExtension/` | Builds the Finder menu and sends paths to the app |
| `diskeed-cli` | `cli/` | Runs the core from a terminal. Bundled with the app |

The project uses Swift 6 with complete concurrency checking. Its only third-party dependency is Sparkle, for [updates](#updates). App models run on the main actor. Copying, scanning, benchmarks and hardware reads run on background threads and publish snapshots.

## File operation boundaries

| Responsibility | Owner | Invariant |
|---|---|---|
| User intent and confirmation | App models, Finder handoff | A request carries paths. The app checks it before starting work. |
| Overlap checks and reservations | `Support/PathAccess.swift` | Resolve paths outside the lock. Compare identities and ancestors under the lock before registering a job. |
| Publication | `Transfer/CopyEngine.swift` | Finish data and metadata in a temporary file. Only an explicit overwrite allows replacing an existing user file. |
| Permanent removal | `Space/Deleter.swift` | Count before confirmation. Check each listed identity against its parent descriptor before removal. |
| Checksums | `Transfer/Checksums.swift` and `TransferModel` | Preserve the source and destination for each export. Ignore callbacks from a cleared queue. |

The transfer engine and the deletion engine both depend on shared file access code in `Support`. Each operation holds its reservation through completion, including failure and cancellation. Closing the Trash request releases its reservation in the system completion handler.

## Copying

`CopyPlanner` lists the sources and separates problems, which prevent the copy, from warnings. `CopyEngine` then guarantees:

- **Sources are only read.** A copy into its own source is refused, and folders that are symbolic links at the destination are not followed. A source that changes while it is copied is reported as failed.
- **Data is written before publication.** Data goes to a temporary `.diskeed-part` file, which is renamed when complete. Unless the user chose to overwrite, the rename does not replace an existing file. Every item claims its name at the destination in the form in which the volume compares names. Two items of one copy therefore never get the same name, even if their names differ only in case on a volume that ignores it: the second one gets a number, whatever the choice for existing files. A numbered name that already holds the same file counts as its copy, so a repeated copy adds nothing. On FAT and exFAT, which lack both exclusive rename and hard links, the engine creates an empty reservation with exclusive create and checks its identity before replacing it. An interruption can leave an empty reservation. The check and rename are separate operations.
- **One bad file does not stop the copy.** A folder whose name is taken by a file is reported once, and its content is left out. A full, read-only or disconnected destination ends the copy, and so does a symbolic link in the place of a folder or a failed synchronization.
- **Retry works per file.** Files from 64 MiB use a name derived from the source path, size and modification time. The engine resumes only a uniquely linked regular file carrying its partial-file attribute under an exclusive lock. It discards the last 16 MiB block and any fractional block, compares every earlier block with the source, and starts over on any mismatch. Cancellation and pause are checked between blocks. If locks or attributes are unavailable, a fresh random name is used. Cleanup skips unmarked, linked and locked files and removes unused marked parts after an hour. A skipped copy can discard its own unused part immediately.
- **Metadata is kept** where the destination supports it: times, permissions, extended attributes, ACLs and symbolic links. A file that is locked in Finder gets its lock after it has its name, because a locked file can be neither renamed nor removed. Permissions are also kept when the user leaves out metadata files. A symbolic link is created with its target only, without its own times and attributes.

`SystemFiles` names the files that macOS creates for itself: `.DS_Store` and `.localized` in any folder, and at the root of a volume the Spotlight index, the event log, the Trash and the storage of versions. The planner leaves them out of folders unless the destination is a built-in disk, and counts them.

The default conflict policy filters on size and modification time, then compares regular files in 1 MiB blocks with cancellation checks. It checks file size and modification time again after reading. An unreadable candidate does not count as identical. The same rules apply to numbered names.

The list of items exists only until the copy ends. The result page uses the totals, and Retry lists the sources again.

No data moves while the engine checks the destination, creates the folders and, at the end, sets their dates and permissions. `TransferStatus.wait` names these steps, an iCloud download, and any five seconds without progress. Creating folders counts towards the progress and the expected time, since it can take a good part of the copy on exFAT.

The volume is synchronized before the copy is reported as finished. Not every volume can do that, so the copy fails only for an error that means lost data: an I/O error, a full or read-only disk, or a destination that is gone. Verification reads the files written in this run again and compares SHA-256 values. Network verification uses up to four readers. Local verification reads one file at a time. A copy that cannot be read is reported as such and not as different, and a disk that disappears ends the verification. For an APFS clone, verification reads and hashes both the source and the clone. Only successful comparisons enter the checksum list. Skipped files do not enter the verification pass.

`Verifier` works after the fact and only reads. It lists the originals, then four workers read each original and its copy at the same time, past the system cache, and compare SHA-256 values. A different size is reported without reading. `ChecksumManifest` reads and writes lists in the format of `shasum`, with the escaping of the GNU tools for names with a backslash or a line break. Each verified copy in a queue writes its own temporary checksum list. The result offers the completed lists in queue order, even if the writes finish out of order. Starting a new transfer manually or quitting clears the lists.

Files are cloned if all sources are on the APFS volume of the destination. Sources on several volumes are handled per source: the planner looks up the name form and the metadata support for each of them and adds up the space they need. Otherwise, files under 64 MB are copied by a bounded worker pool, and larger ones by a reader and a writer thread with shared buffers. From 1 MB, the system cache is bypassed so that progress reflects the disk.

`fcopyfile` writes an extra `._` file per file on exFAT, which halves the speed for small files. Files without metadata worth keeping therefore get only their times and permissions set. Existing `._` files are recognized by their AppleDouble header and left out, since macOS recreates them.

macOS also adds `com.apple.provenance` to new files by itself, which creates a `._` file on exFAT even if nothing else is stored. The engine therefore removes the `._` file of its own temporary file before the rename if it holds nothing else. When the user chose to leave out metadata, the engine copies no extended attributes to volumes without support for them, and always removes this file. Folders created by the copy follow when their content is complete. ACLs are lost on these volumes, as in any copy by macOS.

`CopyPlanner` counts the new items that need a `._` file in `SplitMetadata`, and `shouldAskAboutMetadata` decides whether the app asks. macOS can create `._` files again when another program changes an item.

### Worker selection

Small-file copies start with eight workers locally and twelve over a network. On a reported rotating disk, they use two workers or one when both ends share the disk. Unknown media types stay unknown. For jobs with at least three windows of work, the engine compares two windows of 128 local or 48 network files. It tries four local or sixteen network workers and keeps the new count only for comparable size buckets and sufficient throughput. Errors reduce concurrency. Each worker uses a buffer sized for the batch, capped at 8 MiB.

### Network volumes

SMB volumes behave differently from disks, and differently on each server. On them, the engine

- interleaves parent folders in windows of up to 4,096 items when the pooled queue has more than twelve items, all below 1 MiB, and the source is not known to rotate. This spreads concurrent creates and renames across directories while retaining queue order within each parent.
- skips the pre-rename flag lookup for newly streamed, owner-writable files with plain metadata and no source locks. Resumed files, server copies and files with full metadata still take the lock-preserving path.
- adjusts concurrency for a single parent with at least 128 pooled regular files below 1 MiB unless either disk is known to rotate. Each 64-file window measures successful publication latency and throughput, including reservation and rename time. The initial twelve workers can grow to sixteen or drop to six under contention. Failures halve the limit down to two. Fewer than 24 publications cannot trigger a speed adjustment.
- distributes temporary creates across four private subdirectories for a single newly created flat folder, under the default conflict policy. This requires owner-only permissions without an extended ACL, native metadata storage, sufficient path space and a successful cross-directory publication probe. Existing folders keep same-directory temporary files. Each window checks the identities of the staging directories. Cleanup only attempts to remove the original empty directories. Interruption can leave temporary directories or probe files behind.
- gives temporary files a visible name. SMB marks names that begin with a dot as hidden, and servers can refuse extended attributes for hidden files.
- sets the times after closing a file, because some servers set the modification date when a written file is closed.
- uses the form of a name in which macOS lists it (`listedForm`). Otherwise macOS may not find an existing file whose name has accents or Hangul, although renaming would replace it.
- writes without the cache and checks the result of closing a file, so that no failed write is missed.
- tries exclusive rename and then an exclusive hard link for a new file. If neither is supported, the engine exclusively creates a zero-length reservation and requires a nonblocking file lock on SMB. It verifies that the path still names the same empty, singly linked file before renaming. It remembers a successful hard link or reservation for the job. An existing destination never selects a fallback. The check and rename are separate calls, so another client ignoring the lock can still replace the reservation. An interruption may leave the empty file. Many servers accept permissions without storing them.
- ends the copy when the connection is lost, instead of reporting every remaining file. macOS takes about a minute to give up on a server. Temporary files may then stay on it.

A server can report wrong permissions for a folder. `canCreateFiles` therefore creates and removes a temporary file before a copy is refused.

Within one SMB volume, the server copies files from 1 MB by itself if it supports this, so their data does not pass through the Mac. `ServerCopy` uses a system call without a public declaration. If it is missing or fails, the data is copied through the Mac. The call cannot be interrupted: a pause takes effect after the current file, and a cancellation can take a few seconds. With verification, the data is always copied through the Mac, which has to read it anyway.

## Estimates and diagnosis

```text
time      = bytes ÷ bandwidth + files × per-file overhead + folders × creation
bandwidth = min(source read, target write)
            1 ÷ (1 ÷ read + 1 ÷ write) on one disk
```

Files below 16 MB count with the write speed that the benchmark measured for files of a few megabytes, or 70% of the sequential speed without one. Larger files count with the sequential speed. The time that is left follows the same rule: large files are copied last, so what is left is theirs first.

For an unbenchmarked destination, the app can learn per-file latency from comparable jobs during the current session. It retains up to 32 measurements for one hour, keyed by the source and destination profiles and file size bucket. Only successful transfers of at least 64 files in the same sub-MiB bucket qualify. It excludes retries with conflicts, skipped files, clones, downloads, metadata warnings and server copies. A majority of the last five matching costs must agree within a factor of 1.5 of their median, with at least two measurements. This history stays in memory.

When a sustained benchmark of the destination on the same link shows a cache cliff, the sequential estimate accounts for the bytes before and after that point separately. Each rate is limited by the source. During large files the remaining time uses the median of up to seven recent positive sequential samples, falling back to the live rate with fewer than three.

The values come from the disk's latest benchmark over the same link, or from typical values for the link, which are labeled as estimates. Progress follows estimated time rather than bytes, because small files hold little data but take much of the time.

An actual speed of at least 70% of the expected speed is normal, and below 40% it is clearly low. `Diagnosis` then looks for causes: small files, a slower source or target, a full write cache, other programs, a USB 2.0 link, BOT instead of UASP, a hub, the cable, or heat. For Finder copies, small and large files are judged separately, because Finder's own work dominates small files.

A finding states what a change would gain where numbers exist. A benchmark records the port and the link, so the fastest result of the same disk over another link tells what it reached before. Without one, the typical values of the links are compared. This only counts if the current link cannot carry that speed, since the disk itself may otherwise have become slower. Over the same link, a latest result at least 30% below the best earlier one is reported as a slowdown of the disk. The latest result also tells whether the link limits the disk, at 85% of the typical speed of the link or more, or has room to spare, at 60% or less. In between, nothing is said. For small files, the time of the same data as one archive comes from the estimate, without the time to pack. `Diagnosis.format` compares a plan for a disk with exFAT or FAT with the same files on APFS, where a file wastes half a block of 4 KB on average and takes the typical time of an external disk to create. `ConnectionNotices` picks the findings that another cable or port would fix and tells each of them once per connection. `ConnectionNotifier` in the app sends them.

## Finder copies

Finder publishes a `Progress` for each item it copies, visible only to subscribers of that item or its parent folder. `FinderWatcher` therefore uses FSEvents to learn where files appear in the home folder, `/Users/Shared`, `/Applications` and writable volumes, and subscribes there. Busy folders in `~/Library` are excluded. `FolderInterest` hands a folder on once and again after 15 seconds, so a folder that a build keeps writing to costs nothing per event. A subscription that is not renewed ends after a minute. Subscribing during a copy also works.

Finder adds 32 KB per item to its byte counts, which is subtracted. If the source is not visible, the source disk is inferred from disk reads. Copies under two seconds are not recorded.

The time left comes from the bandwidth and the time per file in the samples of the copy. Finder reports in jumps, and a few small files between them can look like a slow large file. The bandwidth is therefore never taken to be below the average of the last minute.

Apple does not document this behavior, so it can change with a macOS update.

## Deleting

`Deleter` lists the items with `fts` for the confirmation, without following links or entering other volumes. Eight threads remove the files, then the folders one level at a time, deepest first. An item that is already gone counts as deleted, because macOS removes `._` files together with their items. A locked item is reported, not unlocked. `Deleter.refusal` names the paths that are never deleted, and `AppModel.busyPaths` those that a copy or a verification uses.

Move to Trash and Delete Immediately run protection and busy-path checks off the main thread before and after confirmation. Both compare the device, inode and creation time with the selection. Permanent deletion opens the parent without following links, checks the entry with `fstatat` and removes it with `unlinkat` on that descriptor. The final identity check and removal are separate system calls. Trash uses the system recycle operation.

`PathAccess` reserves paths and ancestor identities for the duration of a copy, verification or deletion. The app and CLI share reservations in a private subdirectory of the user's temporary directory. Each record contains SHA-256 digests of paths and file identities. A directory lock serializes registration. Each process holds a file lock until the operation ends, so the next operation can reclaim a stale record after a crash. Overlap is refused if either job deletes. Finder activity is checked separately from the latest observed paths. Unrelated applications and other machines do not participate.

When a deletion ends, the Space page reads the parent folders again, since FSEvents does not report every deletion.

## Space

`SpaceScanner` reads directories with `getattrlistbulk` on eight threads. Each thread finishes one directory before it opens the next, because nested reads can repeat entries endlessly on SMB volumes. Only folders and files of at least 20 MB stay in memory. Hard links count once, in the folder that was read first. When that link is deleted or moved away, the other folders that are known to hold a link are read again, and the first that still has one takes over its size. macOS can report the change of a file with several links under the folder of another link, so a total can stay behind until that folder changes or is scanned again. A volume mounted inside the folder is not entered, and iCloud files are not downloaded. The startup disk is scanned at `/System/Volumes/Data`, where each file appears once.

FSEvents keeps the result current. A saved scan contains the last event ID, so reopening it replays only later changes. Ten seconds after the page is closed, the index is saved and unloaded, and it is loaded again when the page opens. An index is not saved while it catches up with past changes, and one that cannot be saved stays in memory until the next attempt.

`FolderInfo` counts content types for the info panel and the storage bar, by location first and file extension second. For the storage bar, `BreakdownModel` runs it in the background when `BreakdownPolicy` finds that a disk's used space changed by 5 GB, or by 1% of its capacity if that is more, or that the result is a day old. Low Power Mode pauses this. A background count gives way to copies, scans and benchmarks within a second, while a count that the user started goes on. Every count, scan and info panel on a disk stops before the disk is ejected, and the eject is tried again for about a second while they stop. The startup disk is included only with Full Disk Access, which avoids a series of permission prompts.

## Hardware

| Information | Source |
|---|---|
| Disk errors and retries | Optional read and write counters from the block storage driver |
| NVMe health | The DriveHealth C target calls the system NVMe SMART interface on capable devices. It reads only the health log, on demand in the CLI and every minute while the disk page is open |
| Disk throughput | `IOBlockStorageDriver` statistics. Not available for network volumes |
| App throughput | `proc_pid_rusage`, for the current user's processes |
| USB and PCIe links | `IOUSBHostDevice`, `IOPCIDevice` |
| Ports and transports | `IOPort`, `AppleHPMInterface*`, `IOPortTransportStateUSB3`, `IOThunderboltPort` |
| Cable e-marker | `IOPortTransportComponentCCUSBPDSOPp`, decoded as a USB Power Delivery cable VDO |
| Power | `IOPortFeaturePowerSource` |
| Network connection of SMB volumes | `smbutil` for the address of the server and the SMB version, the routing table for the interface, CoreWLAN and the interface data for its speed |

Volumes and ports are read on their own queue, because a server that answers slowly delays the list of volumes by seconds. Live rates continue meanwhile.

A window that is closed, minimized or covered still draws itself again for every value that changes, and without the graphics hardware. `Screen` therefore tells whether a window is on screen, which the menu bar item does not count as. Without one, the models keep their values current but do not pass live rates and progress on to the views, which catch up when a window appears. The start and the end of a copy are always passed on, and the menu bar item has its own values. `SamplingPolicy` then reads volumes and ports every 30 seconds instead of every three, unless a copy, scan or benchmark runs. Processes are the most expensive part of a sample, so they are read every second only while a list of them is on screen, and every five seconds otherwise. Disk throughput is still read every second, so the charts are complete when a window opens.

An animation of SwiftUI works out the layout of the whole window again for every frame, and draws text that fades from one value to the next without the graphics hardware. The rows of the process list change every few seconds, so they are views that Core Animation fades and moves, and their numbers change at once. Network volumes have no UUID, so saved benchmarks identify them by server and share.

`NetworkInspector` finds the interface by connecting a UDP socket to the address, which looks up the route and sends nothing. `NetworkLink` is separate from `VolumeInfo`, because the speed of Wi-Fi changes all the time and would otherwise change the identity of saved benchmarks. The name of the Wi-Fi network is not read, since it needs access to the location.

Most port fields are undocumented and vary by Mac and macOS version. A missing field is left out of the interface: a USB device without a reported speed or version shows neither, and is not rated as too slow.

## Benchmark

The tests bypass the system cache, include the final flush in sequential write times and use random data, so neither caching nor compression inflates the results. Small-file tests follow the same steps as the copy engine, which makes their per-file cost usable for estimates. Test files go to a hidden folder on the disk, or to the user's Caches folder for the startup disk, and are removed afterwards. Cleanup requires a directory with the expected name and contents, an exclusive lock on the owner marker and at least an hour of inactivity. On network volumes, the small-file test uses fewer files, because a server can take 100 ms for each.

## Finder requests

The extension puts a request on a named pasteboard and opens `diskeed://run` with a token. The app accepts it once, within 120 seconds, if the token matches and all paths are absolute. A request that is older is removed from the pasteboard. A web page can open the URL but cannot write the pasteboard, so it cannot start a copy. A program that runs as the user can write the pasteboard and thereby request a copy, as it could copy files by itself. The request is not a privilege boundary.

The extension is sandboxed and neither reads file contents nor writes files. It lists volumes from cached mount information, so a disconnected network volume does not block the menu. Finder shows the menu only below the folders that the extension registers, and the root folder does not include other volumes. The extension therefore registers the root folder and every mounted volume, and again whenever a volume is mounted or ejected. Finder draws the icon of the app on each registered volume in its sidebar, except on the startup disk. The app therefore names the symbol `externaldrive` as `CFBundleSymbolName`, which Finder draws instead, so that disks keep the look of a disk.

## Launch

The app opens its main window itself. `LaunchPolicy` leaves it closed when a request from Finder started the app, which then shows what the request asks for, and when the system started the app at login while the menu bar item is on. A request counts as the cause when it arrives before the launch is finished, and the launch event tells a start at login. The flag of the system for a default launch is not used: it is also unset after the app was forced to quit.

macOS 14 opens the main window on launch by itself. `LaunchWindowHold` makes that window transparent before it is shown and orders it out, so the same decision applies there.

## Updates

Sparkle is the only third-party code. `UpdateController` starts it, and the feed is `appcast.xml` of the latest GitHub release. An update is accepted only if it is signed with the EdDSA key whose public half is built into the app, and macOS checks the Developer ID signature as well.

This is the only use of the network. Sparkle asks on the second launch whether to check automatically, sends no system profile, and Settings turns the check off. A debug build checks only when asked, since it would otherwise offer to replace itself with the latest release.

## Permissions

The app is not sandboxed, because it works with disks and folders beyond those picked in a panel. It runs as the user, without a privileged helper, and uses the hardened runtime. Release builds omit `get-task-allow`, so that other processes cannot attach to an app with Full Disk Access.

macOS offers no way to query Full Disk Access. `FullDiskAccess` tries to open files that it protects and treats only a permission error as missing access.

## Languages

Each bundle has its own string catalog, `Localizable.xcstrings`: the app, the Finder extension and `DiskeedCore`, whose texts are looked up with `localized`. `InfoPlist.xcstrings` translates the permission prompts. The English text in the code is the key, and the catalogs add English plural forms and the Chinese translations.

`scripts/strings.swift` compares the catalogs with the texts that the compiler extracts from the code. `make check` fails if a translation is missing, unused or has other placeholders.

Names that are saved or compared, such as `LinkInfo.name` and `VolumeInfo.profileKey`, do not depend on the language. The findings of a recorded Finder copy stay in the language in which they were recorded.

## Saved data

Settings are in `UserDefaults`. Everything else is in `~/Library/Application Support/Diskeed/`:

| File | Content |
|---|---|
| `benchmarks.json` | The last 200 benchmarks |
| `finder-copies.json` | The last 50 Finder copies, with file names and paths |
| `breakdowns.json` | Content types per disk |
| `scans/*.scan` | Saved scans, in a binary format with a version mark. One of another version, or one with a structure or sizes that cannot be true, is ignored, and the folder is scanned again |

A damaged JSON file is kept with the extension `.damaged`, and Diskeed starts with an empty one.

The arrangement of the menu bar panel is the setting `menuBarModules`, the JSON of `PanelLayout`. Each module is saved with its kind by name, its size and, for a disk, the volume UUID or, without one, the path. A module of a kind that the version does not know is left out when the layout is read, and values that a kind does not allow are replaced, so that a layout from another version still opens.

Formats only gain optional fields, so that older files still load. `FolderSummary.Kind` is stored by position: its cases are never reordered, and adding one discards saved breakdowns.
