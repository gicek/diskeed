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

## Copying

`CopyPlanner` lists the sources and separates problems, which prevent the copy, from warnings. `CopyEngine` then guarantees:

- **Sources are only read.** A copy into its own source is refused, and folders that are symbolic links at the destination are not followed. A source that changes while it is copied is reported as failed.
- **A file is complete or absent.** Data goes to a temporary `.diskeed-part` file, which is renamed when complete. Unless the user chose to overwrite, the rename does not replace an existing file. Every item claims its name at the destination in the form in which the volume compares names. Two items of one copy therefore never get the same name, even if their names differ only in case on a volume that ignores it: the second one gets a number, whatever the choice for existing files. A numbered name that already holds the same file counts as its copy, so a repeated copy adds nothing. Temporary files that an interrupted copy left behind are removed from the folders of the next copy once they are an hour old.
- **One bad file does not stop the copy.** A folder whose name is taken by a file is reported once, and its content is left out. A full, read-only or disconnected destination ends the copy, and so does a symbolic link in the place of a folder or a failed synchronization.
- **Retry works per file.** An interrupted file starts over, except for files from 64 MB. Their temporary name follows from the item, its size and its modification time, so the next copy of the same file finds what the interrupted one wrote. It keeps whole blocks of 16 MB without the last one, if the last block it keeps holds the same data as the source, and writes the rest. With verification, the whole file is read and compared as usual. On volumes with locks, the file is locked from the first byte until it has its final name, so a second copy of the same file into the same folder uses a name of its own. When the file turns out to be at the destination already, what was written of it is removed. A cancellation and an error still remove the temporary file: what remains comes from a disk that was unplugged, a lost connection or an app that was ended.
- **Metadata is kept** where the destination supports it: times, permissions, extended attributes, ACLs and symbolic links. A file that is locked in Finder gets its lock after it has its name, because a locked file can be neither renamed nor removed. Permissions are also kept when the user leaves out metadata files. A symbolic link is created with its target only, without its own times and attributes.

`SystemFiles` names the files that macOS creates for itself: `.DS_Store` and `.localized` in any folder, and at the root of a volume the Spotlight index, the event log, the Trash and the storage of versions. The planner leaves them out of folders unless the destination is a built-in disk, and counts them.

The list of items exists only until the copy ends. The result page uses the totals, and Retry lists the sources again.

The volume is synchronized before the copy is reported as finished. Not every volume can do that, so the copy fails only for an error that means lost data: an I/O error, a full or read-only disk, or a destination that is gone. Verification reads the files written in this run again and compares SHA-256 values. A copy that cannot be read is reported as such and not as different, and a disk that disappears ends the verification. Skipped and cloned files are not verified.

`Verifier` works after the fact and only reads. It lists the originals, then four workers read each original and its copy at the same time, past the system cache, and compare SHA-256 values. A different size is reported without reading. `ChecksumManifest` reads and writes lists in the format of `shasum`, with the escaping of the GNU tools for names with a backslash or a line break. The checksums of a verified copy are written to a temporary file when it ends, because the list of a large copy would take up much memory while the result is on screen.

Files are cloned if all sources are on the APFS volume of the destination. Sources on several volumes are handled per source: the planner looks up the name form and the metadata support for each of them and adds up the space they need. Otherwise, files under 64 MB are copied by eight workers, and larger ones by a reader and a writer thread with shared buffers. From 1 MB, the system cache is bypassed so that progress reflects the disk.

`fcopyfile` writes an extra `._` file per file on exFAT, which halves the speed for small files. Files without metadata worth keeping therefore get only their times and permissions set. Existing `._` files are recognized by their AppleDouble header and left out, since macOS recreates them.

macOS also adds `com.apple.provenance` to new files by itself, which creates a `._` file on exFAT even if nothing else is stored. The engine therefore removes the `._` file of its own temporary file before the rename if it holds nothing else. When the user chose to leave out metadata, the engine copies no extended attributes to volumes without support for them, and always removes this file. Folders created by the copy follow when their content is complete. ACLs are lost on these volumes, as in any copy by macOS.

`CopyPlanner` counts the new items that need a `._` file in `SplitMetadata`, and `shouldAskAboutMetadata` decides whether the app asks. macOS can create `._` files again when another program changes an item.

### Network volumes

SMB volumes behave differently from disks, and differently on each server. On them, the engine

- gives temporary files a visible name. SMB marks names that begin with a dot as hidden, and servers can refuse extended attributes for hidden files.
- sets the times after closing a file, because some servers set the modification date when a written file is closed.
- uses the form of a name in which macOS lists it (`listedForm`). Otherwise macOS may not find an existing file whose name has accents or Hangul, although renaming would replace it.
- writes without the cache and checks the result of closing a file, so that no failed write is missed.
- skips what the volume does not offer: renaming without replacing, and permissions, which many servers accept but do not store.
- ends the copy when the connection is lost, instead of reporting every remaining file. macOS takes about a minute to give up on a server. Temporary files may then stay on it.

A server can report wrong permissions for a folder. `canCreateFiles` therefore creates and removes a temporary file before a copy is refused.

Within one SMB volume, the server copies files from 1 MB by itself if it supports this, so their data does not pass through the Mac. `ServerCopy` uses a system call without a public declaration. If it is missing or fails, the data is copied through the Mac. The call cannot be interrupted: a pause takes effect after the current file, and a cancellation can take a few seconds. With verification, the data is always copied through the Mac, which has to read it anyway.

## Estimates and diagnosis

```text
time      = bytes ÷ bandwidth + files × per-file overhead
bandwidth = min(source read, target write)
            1 ÷ (1 ÷ read + 1 ÷ write) on one disk
```

Files below 16 MB count with the write speed that the benchmark measured for files of a few megabytes, or 70% of the sequential speed without one. Larger files count with the sequential speed. The time that is left follows the same rule: large files are copied last, so what is left is theirs first.

The values come from the disk's latest benchmark over the same link, or from typical values for the link, which are labeled as estimates. Progress follows estimated time rather than bytes, because small files hold little data but take much of the time.

An actual speed of at least 70% of the expected speed is normal, and below 40% it is clearly low. `Diagnosis` then looks for causes: small files, a slower source or target, a full write cache, other programs, a USB 2.0 link, BOT instead of UASP, a hub, the cable, or heat. For Finder copies, small and large files are judged separately, because Finder's own work dominates small files.

A finding states what a change would gain where numbers exist. A benchmark records the port and the link, so the fastest result of the same disk over another link tells what it reached before. Without one, the typical values of the links are compared. This only counts if the current link cannot carry that speed, since the disk itself may otherwise have become slower. Over the same link, a latest result at least 30% below the best earlier one is reported as a slowdown of the disk. The latest result also tells whether the link limits the disk, at 85% of the typical speed of the link or more, or has room to spare, at 60% or less. In between, nothing is said. For small files, the time of the same data as one archive comes from the estimate, without the time to pack. `Diagnosis.format` compares a plan for a disk with exFAT or FAT with the same files on APFS, where a file wastes half a block of 4 KB on average and takes the typical time of an external disk to create. `ConnectionNotices` picks the findings that another cable or port would fix and tells each of them once per connection. `ConnectionNotifier` in the app sends them.

## Finder copies

Finder publishes a `Progress` for each item it copies, visible only to subscribers of that item or its parent folder. `FinderWatcher` therefore uses FSEvents to learn where files appear in the home folder, `/Users/Shared`, `/Applications` and writable volumes, and subscribes there. Busy folders in `~/Library` are excluded. `FolderInterest` hands a folder on once and again after 15 seconds, so a folder that a build keeps writing to costs nothing per event. A subscription that is not renewed ends after a minute. Subscribing during a copy also works.

Finder adds 32 KB per item to its byte counts, which is subtracted. If the source is not visible, the source disk is inferred from disk reads. Copies under two seconds are not recorded.

Apple does not document this behavior, so it can change with a macOS update.

## Space

`SpaceScanner` reads directories with `getattrlistbulk` on eight threads. Each thread finishes one directory before it opens the next, because nested reads can repeat entries endlessly on SMB volumes. Only folders and files of at least 20 MB stay in memory. Hard links count once, in the folder that was read first. When that link is deleted or moved away, the other folders that are known to hold a link are read again, and the first that still has one takes over its size. macOS can report the change of a file with several links under the folder of another link, so a total can stay behind until that folder changes or is scanned again. A volume mounted inside the folder is not entered, and iCloud files are not downloaded. The startup disk is scanned at `/System/Volumes/Data`, where each file appears once.

FSEvents keeps the result current. A saved scan contains the last event ID, so reopening it replays only later changes. Ten seconds after the page is closed, the index is saved and unloaded, and it is loaded again when the page opens. An index is not saved while it catches up with past changes, and one that cannot be saved stays in memory until the next attempt.

`FolderInfo` counts content types for the info panel and the storage bar, by location first and file extension second. For the storage bar, `BreakdownModel` runs it in the background when `BreakdownPolicy` finds that a disk's used space changed by 5 GB, or by 1% of its capacity if that is more, or that the result is a day old. Low Power Mode pauses this. A background count gives way to copies, scans and benchmarks within a second, while a count that the user started goes on. Every count, scan and info panel on a disk stops before the disk is ejected, and the eject is tried again for about a second while they stop. The startup disk is included only with Full Disk Access, which avoids a series of permission prompts.

## Hardware

| Information | Source |
|---|---|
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

The tests bypass the system cache, include the final flush in sequential write times and use random data, so neither caching nor compression inflates the results. Small-file tests follow the same steps as the copy engine, which makes their per-file cost usable for estimates. Test files go to a hidden folder on the disk, or to the user's Caches folder for the startup disk, and are removed afterwards. The next benchmark removes what a crash left behind, once nothing has written to it for an hour, so that it never takes the files of a benchmark that still runs elsewhere. On network volumes, the small-file test uses fewer files, because a server can take 100 ms for each.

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

Formats only gain optional fields, so that older files still load. `FolderSummary.Kind` is stored by position: its cases are never reordered, and adding one discards saved breakdowns.
