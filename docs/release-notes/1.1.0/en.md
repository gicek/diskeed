### New

- **Verify**: compare existing copies with their originals by SHA-256, and save or check checksum lists in the
  format of `shasum -a 256`. A finished transfer and a Finder copy in the history offer the verification, and the
  Finder menu has **Verify a Copy…** and **Check the Checksums**.
- **Notifications**: Diskeed tells when an external disk is connected slower than another cable or port would
  allow, also for a disk that was connected while Diskeed did not run, and when an ejected disk can be unplugged.
  Turn them off in Settings.
- **Diagnosis**: findings state what a change would gain, report a disk that got slower than in earlier
  benchmarks, and say whether the connection limits it.
- **exFAT**: before a copy to an exFAT or FAT disk, Diskeed states what the format costs in space and time
  compared with APFS.
- **Resume**: a large file interrupted by an unplugged disk, a lost connection or the end of the app continues
  where it stopped.

### Fixed

- The remaining time of large files uses the sequential speed, and a cloned copy shows no expected time.
- Locked files, and names that differ only in case, are copied safely.
- A copy requested from Finder never overwrites because of an earlier choice.
- The originals of a Finder copy are found when a folder repeats a name.
- Folders with hard links count their size correctly.
- Diskeed asks before quitting during a verification, and tries an eject again while the apps using the disk stop.
- Values that macOS does not report are left out instead of guessed.
- Result cards and charts stay in place when their content changes.
- Less CPU and memory while idle, and no work on the main thread while a scan starts.
- `diskeed-cli` keeps errors out of its output and ends a benchmark in order.
