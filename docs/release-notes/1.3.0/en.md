### New

- View temperature, remaining spare capacity, wear and media errors for supported NVMe drives. The volume details and command-line tool also show driver errors and retries when available.

### Improved

- Small-file transfers adapt to the drive and network. On SMB shares, Diskeed spreads work across folders and adjusts concurrency as the server responds.
- More SMB servers can accept new files safely when exclusive rename and hard links are unavailable. Diskeed locks and checks an empty reservation before renaming the completed file.
- Transfer estimates account for sustained write speed and recent small-file transfers on the same route.

### Fixed

- Smart copies compare file contents before skipping files with matching sizes and modification dates, including numbered copies.
- Verified APFS clones are checked against their originals and included in exported SHA-256 lists.
- The app and command-line tool coordinate access to reduce conflicts between simultaneous operations.
