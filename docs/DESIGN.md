# Design

What Diskeed does and how it behaves. The implementation is in [ARCHITECTURE.md](ARCHITECTURE.md).

## Principles

1. **Explain, don't just measure.** Every conclusion shows the numbers behind it.
2. **Never risk the user's files.** Copy, don't move. Nothing is overwritten unless the user asks.
3. **Be honest about uncertainty.** Estimates are labeled, and values the system does not provide are left out.
4. **Stay out of the way.** Background work gives way to copies, and the interface stays still while data changes.

## Out of scope

- Moving or synchronizing files, and backup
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

When no destination benchmark is available, recent copies of similar small files between the same disks can refine the estimate during this session.

Before a copy, the page shows problems that prevent it, warnings and the estimated time. During the copy, it compares the current speed with the speed that is reasonable for the files being copied, and names the likely cause of a difference. Afterwards it lists failed files, below the charts, so that a growing list does not move them.

Files with the same name are handled in one of three ways:

| Choice | Result |
|---|---|
| Skip identical, keep both otherwise (default) | Regular files must match in size and contents, with modification times within two seconds. Symbolic links must have the same target. A file that is kept beside another gets a number, and a repeated copy finds it under that name again |
| Skip all | Existing files stay as they are |
| Overwrite | Existing files are replaced |

Retry prepares the same copy again. Finished files are skipped, unless Overwrite is chosen. When the disk supports locks and a marker, an interrupted large file can resume after every retained block has been compared with the source. The result says how much was kept. If an SMB server supports neither exclusive rename nor hard links, Diskeed tries to reserve and lock a new name. The copy fails if the server cannot safely identify the reservation. Copies requested from Finder queue up. The queue stops after a failure or cancellation, so that the result stays visible.

Files that macOS creates for itself, such as `.DS_Store`, are left out of copies to external disks, network volumes and disk images. The page says how many. A file of this kind that is chosen by itself is copied, and Settings turns the rule off.

Disks such as exFAT cannot store Mac metadata, so macOS puts it in extra `._` files, which take up at least one cluster each. Diskeed creates them only for items with tags, download sources, custom icons, resource forks or similar metadata. If these files would take up at least 100 MB and 5% of the space for the content, or would no longer fit on the disk, Diskeed asks before the copy whether to leave the metadata out. The question shows the estimated space and how many items have tags, comments, custom icons or resource forks. Settings can make either answer permanent. Other disks, existing files and copies made in Finder are not affected.

Before a copy to an external disk with exFAT or FAT, Diskeed states what the format costs for these files compared with APFS: the space that the clusters and `._` files take up, and the time to create the files, from the benchmark of the disk or labeled as typical. It says so only from 100 MB and 5% of the data, or from 30 seconds. Diskeed does not format disks. The text names what a change of the format means: the disk is erased, and Windows cannot read APFS.

### Disk health

Disk details show the read and write errors and retries reported by the storage driver. These counters cover the current driver session. On supported NVMe devices, details also include temperature, the critical warning bit mask, available spare capacity, estimated endurance used, host writes, media errors and unsafe shutdowns. Endurance used can exceed 100%. The controller estimates wear, so this value does not predict the date of failure. Missing values are omitted. USB adapters and network shares may expose no health data.

### Verification

The Verify tab compares originals with the copies of the same names in a folder, such as the destination of a transfer. It reads both sides completely, compares SHA-256 checksums, and changes nothing. The result names every file that differs, is missing or cannot be read, with the sizes where they differ. Files that only the folder of the copies holds are not looked at, and files that a transfer leaves out, such as `.DS_Store`, are not missing. A finished transfer without verification offers this comparison, unless files of the same name existed, since the copies may then have other names. A finished copy in the history of Finder copies offers it in its context menu, with the originals filled in where Finder showed them.

A list of checksums is a text file in the format of `shasum -a 256`, with paths relative to the folder of the items. The tab saves one for the originals, and a verified transfer saves one for the files it successfully verified, including APFS clones. Save Checksums keeps separate lists for the verified copies of a queue until New Transfer or quit. A file that ends in `.sha256` in place of the originals is checked against the files in the chosen folder.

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
| Delete Immediately… | Files and folders, not whole disks |

Diskeed does not need to be running. A benchmark requested during a copy opens the page without starting.

Move to Trash and Delete Immediately share the same checks for protected folders and busy items. Delete Immediately, here and in the context menu of Space, removes items without the Trash. Diskeed counts the items and asks, with their number and size. A panel shows the progress, can stop, and lists what could not be deleted and why. Whole disks, the folders of macOS, the home folder and its standard folders, and items that a copy or a verification uses are refused.

## Menu bar

The item can show transfers (on by default) and system throughput (off by default). With both on, a transfer takes the place of the throughput while it runs.

The panel holds modules that the user arranges. A small module takes half the width and shares a row with the next small module; a wide module takes a row of its own. A small module without a partner keeps its width and leaves the other half empty. Each module has a fixed height for its size, and shows a short note instead of hiding when it has nothing to show, so that changing data does not move the panel. Only the lists of disks grow with what is connected. The panel is at most three fifths of the screen high and scrolls beyond that. Without a saved arrangement it shows copies in progress, all disks and active apps.

| Module | Sizes | Shows |
|---|---|---|
| Throughput | Small, wide | Read and write speed of all disks, averaged over three seconds. Wide adds the last minute as a chart |
| Disk | Small, wide | Free space, a bar and the speeds of one disk. Wide adds the content of the space and Eject |
| All Disks | Wide | Every mounted disk with its space and speeds |
| Active Apps | Wide | The apps that read or write the most, in 3, 4 or 6 rows |
| Copies in Progress | Wide | Transfers of Diskeed, with Pause, and Finder copies, with progress, speed and time left |
| Recent Finder Copies | Wide | The last three Finder copies: result, route, average speed, time, and a mark for notes about the speed |
| Needs Attention | Small, wide | The problems of all disks, as on the overview. Small shows their number and the first; wide up to three with their numbers |
| Connection | Small, wide | The link of a disk and its theoretical limit, or the finding that slows it down. Wide shows every step from port to disk and marks the one that sets the limit |
| Network Volume | Small, wide | The medium and link speed to a server, the Wi-Fi signal and band, the SMB version, encryption and the theoretical limit |
| Ports | Small, wide | How many ports are in use, with the power or a problem. Wide lists every port with its speed or power |
| Content | Wide | The used space of a disk by kind of file, with the four largest kinds. Offers to count it when it was not counted |
| Latest Benchmark | Small, wide | The sequential speeds of a disk. Wide adds small files and the date |
| Eject | Small, wide | Ejects all external disks, network volumes and disk images. Wide lists each with its own button |
| Shortcuts | Small, wide | New Transfer, Analyze Space, Verify and Benchmark |

Modules of a disk follow a chosen disk, recognized by its volume UUID, or the first external disk or network volume. A chosen disk that is not connected shows its name and Not connected. A disk can have several modules of the same kind; every other kind appears once.

Clicking a module opens its page in the main window. The edit button at the bottom of the panel, or Edit Panel in Settings, opens a window with the panel and live data on the left, and the library of modules with the options of the selected module on the right. Modules are added with the plus button or by dragging them into the panel, arranged by dragging or with Move Up and Move Down, and removed with the minus button, the Delete key or the context menu. Presets replace the whole arrangement: Standard, External Disks, Network Storage and Minimal.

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
