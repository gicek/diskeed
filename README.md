# Diskeed

**See how fast your Mac's disks are working, whether that speed is reasonable, and what limits it.**

Diskeed is a native macOS disk tool. It combines the link a disk negotiated, its measured speed and the sizes of the files being copied to explain the speed you see. It follows the copies you make in Finder, and it can copy files itself.

## Features

- **Overview**: live throughput, capacity and link of every disk, the apps using them, and problems that need attention. A notification tells when a disk is connected slower than it could be, and when an ejected disk can be unplugged.
- **Finder copies**: progress, remaining time and an analysis of copies made in Finder, detected automatically.
- **Transfers**: copy with a time estimate, live diagnosis, a queue, retry and optional SHA-256 verification.
- **Verification**: compare an existing copy with its originals, check files against a list of SHA-256 checksums, or save such a list. It reads `shasum` lists and writes them.
- **Finder menu**: show the size of files and folders, copy them to another disk, verify a copy of them, or benchmark a disk.
- **Space**: a treemap and the largest files of a disk or folder, updated live.
- **Benchmark**: sequential, random 4K, small-file and sustained-write speed.
- **Ports**: protocols, cable capability, power and connected devices.
- **Menu bar**: transfer progress or disk throughput.

## Compared with Finder

Time to copy the same files from the built-in disk to an external SSD, until the data is on the disk:

| Files | Finder | Diskeed | Difference |
|---|---|---|---|
| 5,000 files of 16 KB (80 MB) | 81.4 s | **6.9 s** | Diskeed is 11.8 times as fast |
| 2,000 of 50 KB, 200 of 5 MB, one of 1 GB (2.1 GB) | 36.0 s | **11.7 s** | Diskeed is 3.1 times as fast |
| One file of 3 GB | 10.1 s | 9.1 s | No clear difference: 9.5 to 17.1 s and 7.9 to 15.0 s |

Diskeed helps most with many small files. The time for the large file depends on the state of the SSD, which wrote more slowly after many small files. In separate tests without small files beforehand, Diskeed took 3.4 to 5.3 s and Finder 7.7 to 16.4 s.

These are medians of five runs each, in turns, on a Mac with M5 Pro and macOS 27.2 and a 10 Gbps USB SSD formatted as exFAT. Finder was controlled by a script, verification in Diskeed was off, and every copy was compared with its source. Other disks, formats and files give other results. [Measure your own](docs/DEVELOPMENT.md#comparison-with-finder).

## Install

Download [Diskeed.dmg](https://github.com/gicek/diskeed/releases/latest/download/Diskeed.dmg), open it and drag Diskeed to Applications. It requires a Mac with Apple silicon and macOS 14 or later.

Diskeed updates itself. It asks before it checks for new versions, and **Settings > About** turns the check off.

The interface is in English, Simplified Chinese and Traditional Chinese, and follows the system language.

## Build and run

Building requires a Mac with Apple silicon, Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
make run
```

This builds and starts the debug app, signed ad hoc. For daily use, [set up signing](docs/DEVELOPMENT.md#signing) and run `make run-release`: macOS then keeps the permissions you grant, and copies and benchmarks run at full speed.

In the app, Settings turns on the Finder menu and leads to Full Disk Access, which is optional and makes space totals complete.

## Privacy and safety

- Diskeed collects no data. Its only network request is the check for updates on GitHub, which sends nothing about you or your Mac and can be turned off. History and caches stay in `~/Library/Application Support/Diskeed/`.
- It copies and never moves. Source files are never changed, and existing files are kept unless you choose to overwrite them.
- The only way to delete your files in Diskeed is Move to Trash, which asks first.

## Documentation

- [Design](docs/DESIGN.md): scope, behavior and interface rules
- [Architecture](docs/ARCHITECTURE.md): structure, guarantees, algorithms and data
- [Development](docs/DEVELOPMENT.md): building, testing, releasing and the command-line tool

Diskeed is available under the [MIT License](LICENSE). It includes [Sparkle](https://sparkle-project.org) for updates. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Read [AGENTS.md](AGENTS.md) before changing the code. Its rules apply to people and coding agents.
