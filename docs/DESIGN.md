# Design

What Diskeed does and how it behaves. The implementation is in [ARCHITECTURE.md](ARCHITECTURE.md).

## Principles

1. **Explain, don't just measure.** Every conclusion shows the numbers behind it.
2. **Never risk the user's files.** Copy, don't move. Nothing is overwritten unless the user asks.
3. **Be honest about uncertainty.** Estimates are labeled, and values the system does not provide are left out.
4. **Stay out of the way.** Background work gives way to copies, and the interface stays still while data changes.

## Out of scope

- Moving or synchronizing files, and backup
- Deleting files permanently
- Repairing, formatting or partitioning disks
- Features that need root, such as the activity of other users' processes

## Interface rules

- Navigation uses system components with Liquid Glass. Content sits on `Color.cardFill` cards, without glass.
- The interface is designed for macOS 26. On macOS 14 and 15 the same pages use bordered buttons and material in place of glass. `Components/Compatibility.swift` holds every such replacement, so that pages have no availability checks.
- Reads are blue and writes are orange. A color belongs to a kind, never to its rank, and always comes with a text label.
- Changing data does not move the interface. Rates use fixed columns, the menu bar item has a fixed width, and process lists keep their order for a few seconds.
- Charts, storage bars and icon-only buttons have accessibility labels.

## Languages

The interface is in English, Simplified Chinese and Traditional Chinese. It follows the preferred languages of macOS and uses English if none of them is supported. System Settings can set another language for Diskeed alone. `diskeed-cli` always writes English, so that scripts can rely on its output.

## Pages

The sidebar lists five pages and every mounted disk.

| Page | Behavior |
|---|---|
| Overview | Total throughput over the last minute, Finder copies in progress, warnings, disks and active apps |
| Transfer | Finder copies with their history, new transfers, and the verification of existing copies |
| Space | Treemap with a list, or the largest files. Opens with the previous result and then catches up with changes |
| Benchmark | Runs the tests on a disk and keeps the results |
| Ports | State, cable, power and devices of each physical port |
| Disk | Live rates, content of the used space, the chain from port to disk with the limiting link, and the latest benchmark. Network volumes have no live rates or content. For SMB, the chain shows the interface, the type and speed of the network, and the server. It marks no limit, because the network behind the first hop is not visible |

### Transfer

Before a copy, the page shows problems that prevent it, warnings and the estimated time. During the copy, it compares the current speed with the speed that is reasonable for the files being copied, and names the likely cause of a difference. Afterwards it lists failed files, below the charts, so that a growing list does not move them.

Files with the same name are handled in one of three ways:

| Choice | Result |
|---|---|
| Skip identical, keep both otherwise (default) | Identical means the same size and modification time, or the same target for a symbolic link. A file that is kept beside another gets a number, and a repeated copy finds it under that name again |
| Skip all | Existing files stay as they are |
| Overwrite | Existing files are replaced |

Retry prepares the same copy again. Finished files are skipped, unless Overwrite is chosen. A large file that was interrupted by an unplugged disk, a lost connection or the end of the app continues where it stopped, and the result says how much was kept. Copies requested from Finder queue up. The queue stops after a failure or cancellation, so that the result stays visible.

Files that macOS creates for itself, such as `.DS_Store`, are left out of copies to external disks, network volumes and disk images. The page says how many. A file of this kind that is chosen by itself is copied, and Settings turns the rule off.

Disks such as exFAT cannot store Mac metadata, so macOS puts it in extra `._` files, which take up at least one cluster each. Diskeed creates them only for items with tags, download sources, custom icons, resource forks or similar metadata. If these files would take up at least 100 MB and 5% of the space for the content, or would no longer fit on the disk, Diskeed asks before the copy whether to leave the metadata out. The question shows the estimated space and how many items have tags, comments, custom icons or resource forks. Settings can make either answer permanent. Other disks, existing files and copies made in Finder are not affected.

Before a copy to an external disk with exFAT or FAT, Diskeed states what the format costs for these files compared with APFS: the space that the clusters and `._` files take up, and the time to create the files, from the benchmark of the disk or labeled as typical. It says so only from 100 MB and 5% of the data, or from 30 seconds. Diskeed does not format disks. The text names what a change of the format means: the disk is erased, and Windows cannot read APFS.

### Verification

The Verify tab compares originals with the copies of the same names in a folder, such as the destination of a transfer. It reads both sides completely, compares SHA-256 checksums, and changes nothing. The result names every file that differs, is missing or cannot be read, with the sizes where they differ. Files that only the folder of the copies holds are not looked at, and files that a transfer leaves out, such as `.DS_Store`, are not missing. A finished transfer without verification offers this comparison, unless files of the same name existed, since the copies may then have other names. A finished copy in the history of Finder copies offers it in its context menu, with the originals filled in where Finder showed them.

A list of checksums is a text file in the format of `shasum -a 256`, with paths relative to the folder of the items. The tab saves one for the originals, and a verified transfer saves one for the files it wrote. A file that ends in `.sha256` in place of the originals is checked against the files in the chosen folder.

### Notifications

When an external disk is connected with a finding that another cable or port would fix, Diskeed sends a notification: a disk that dropped to USB 2.0, or one that was faster in an earlier benchmark over another connection. The text holds the numbers of the finding, and a click opens the page of the disk. A finding is told once for as long as it lasts. A disk that is connected when Diskeed starts is told if it was connected this way while Diskeed did not run, and not again if the last run told it already. macOS asks for the permission with the first notification. Settings turns the notifications off.

When an external disk is ejected in Diskeed, a notification tells that it can be unplugged, once macOS has written everything and released the disk. The result of a transfer to a disk that can be ejected offers Eject.

### Storage bar

Used space is divided by content type, largest first. Types below 1% join Other. Space that cannot be read counts as System on the startup disk and as Other elsewhere, so the segments always add up to the used space.

## Finder menu

One **Use Diskeed** submenu in the context menu:

| Command | Available for |
|---|---|
| View Info | Files, folders and disks. Opens a small panel with size, content types, largest items and copy estimates |
| Copy to *disk* | Files and folders, for each writable volume in `/Volumes` that does not hold them already |
| Copy to… | Files and folders |
| Paste Here, Paste into *folder* | The folder of the window or a single selected folder, when files are on the pasteboard |
| Verify a Copy… | Files and folders. Asks for the folder that holds their copies and compares them |
| Check the Checksums | A single `.sha256` file. Checks the files beside it against the list |
| Benchmark | Writable volumes in `/Volumes` |

Diskeed does not need to be running. A benchmark requested during a copy opens the page without starting.

## Menu bar

The item can show transfers (on by default) and system throughput (off by default). With both on, a transfer takes the place of the throughput while it runs. The panel lists active copies, disks and active apps.

With the item on, closing the main window keeps Diskeed running.

## Settings

The window lists its panes on the left: General, Transfer, Finder Menu and About, which shows the version and holds the updates. It keeps one size, whatever the pane holds, and a setting whose name does not say it all explains itself in a line below.

With Open at login, Diskeed starts in the menu bar without a window. It opens the main window only if the menu bar item is turned off.

## Shortcuts

| Shortcut | Action |
|---|---|
| ⌘1–⌘5 | Open a page |
| ⌘N | New transfer |
| ⌘0 | Main window |
| ⌘↑, ⌘R, Space | In Space: up one level, scan again, Quick Look |
