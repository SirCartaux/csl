# CSL Transfers

Open **TRANSFERS…** from CSL's menu bar menu or search for **transfer** in the launcher. Choose Kopie, Move or ZIP and select files and a destination, or drop files onto the window. Multiple transfers are queued so they do not compete for disk bandwidth.

During an active job CSL shows a compact status panel on the display under the pointer. It leaves keyboard focus in Finder, uses the launcher’s entrance and exit animations and starts closing as soon as verification and publication succeed. The next queued job takes over the panel. Errors and low-space warnings remain available through **Details**. Open **TRANSFERS…** for history, pause/resume and manual jobs.

## Mini mode and cancellation

Click **Mini** to collapse the panel into a small ring at the top right of the display. The percentage tracks file data. At 100% CSL may still be verifying the copy. Click the bubble to expand it. New warnings expand it automatically.

Select **Pausieren** to keep a job resumable. Select **Abbrechen** on the panel or in the transfer window to stop a running, paused or queued job permanently. CSL cleans up the unfinished staging data. Published items stay in place, and completed moves are not rolled back. If a move stops after publication but before the original reaches Trash, both copies can remain. If cleanup cannot finish, reconnect the original destination and choose **Aufräumen**.

## ZIP extraction

Select **ZIP**, choose one or more archives and a destination. Each archive produces its own folder. CSL streams stored or DEFLATE data, checks the archive CRC32 and reads back the staged file for SHA-256 verification before publication. After a pause, completed members are verified and the interrupted member starts again. ZIP64 is supported. Encrypted and multipart archives are unsupported. Extraction checks paths, target collisions, link chains, expanded sizes and free space. Download quarantine is propagated to extracted files. Archives are limited to 100,000 members and 1 TiB of expanded data per archive. These checks do not authenticate the publisher.

## Finder integration

CSL leaves ⌘C and the native file clipboard intact. In Finder, ⌘V copies with CSL and ⌥⌘V moves with CSL. Other apps, text paste, Finder search and renaming retain normal behavior. Finder's context-menu commands and drag-and-drop operations are not intercepted.

The integration uses an accessibility event tap and Finder automation. Enable CSL in **System Settings → Privacy & Security → Accessibility** and allow Finder automation when macOS asks on first paste. **Finder verbinden** opens the accessibility request; **Finder deaktivieren** immediately restores native Finder shortcuts. Without accessibility access, CSL does not intercept anything. Manual file selection works without Finder automation. Normal folders and the desktop are supported; Finder virtual locations such as Recents or search results may have no usable destination and produce an error without starting a copy.

## Large transfers and system disk space

CSL streams file content into the staging area on the destination. Each reader reuses a 1 MiB buffer. For streamed files of at least 16 MiB on separate volumes, CSL re-reads the source and staged copy concurrently for SHA-256 verification. It checks the published destination again before moving the original to Trash. The interface keeps only the latest pending progress update.

The system disk stores a JSON journal with paths, offsets and checksums. Its size depends on the number of entries. At startup and during checkpoints, CSL pauses if the journal volume reports less than 64 MiB free. Free some space and select **Fortsetzen**. The destination space override applies only to the destination estimate.

## Recovery and guarantees

- The complete source tree is scanned before file data is written. The initial storage check uses remaining logical file sizes plus 16 MB for overhead. It is an estimate: metadata/resource forks, quotas, other writers and changing free space can still exhaust a disk. **Trotzdem starten** explicitly overrides a low-space warning for that attempt.
- Each job has a versioned JSON `.csltransfer` journal in CSL's application-support `transfers` directory. Partials live on the destination in a private `.csl-transfer-<UUID>/payload` directory. Keep that folder and the journal to resume. A small ownership marker remains after completion.
- Checkpoints are saved atomically and synchronized; payload data is synchronized before a checkpoint. Pause, write errors, drive disconnection, app shutdown and process interruption preserve the partial data. On app restart jobs wait for **Fortsetzen**.
- Resume checks source identity, size and modification date and compares retained bytes with the source. It resumes writing at the validated offset. Verification reads may start at byte zero; the file data is not rewritten from zero. Changed sources or corrupted partial data stop with an explicit error.
- SHA-256 verifies each regular file's data fork against both the source and the written payload. Extended attributes, resource forks, permissions, ACLs and timestamps are copied using macOS `copyfile` metadata support. A metadata error prevents successful publication. Symlinks are reproduced without traversing their targets. Empty folders, hidden files and packages are included. Device files, FIFOs and sockets are rejected.
- Existing destination names receive a new `Kopie` name. Final publication uses an exclusive atomic rename for each selected top-level item; a concurrent naming conflict fails without replacing the other file. A crash after publication is reconciled by checking the saved file identity and published content. Legacy interrupted journals without an identity at this boundary require manual inspection. A batch can contain already finished top-level items when another fails; this is not an all-or-nothing transaction across a selection.
- Move first copies and verifies, then sends the original to Trash. A removal error leaves the verified destination and original intact. A journaled removal intent also handles interruption immediately after trashing. Drives that do not support Trash may therefore complete the copy but report an incomplete move. Cancelling a move discards only temporary transfer data.
- The destination volume UUID is checked when available. Network filesystems that cannot provide exclusive rename or macOS metadata semantics fail safely and retain partials; support depends on the target filesystem. Hard links become independent files. New regular files use filesystem clones when available and stream otherwise. Source and destination content are verified on both paths.

The graph shows actual throughput samples, not a simulated animation. ETA covers remaining data copying and is unavailable during scanning or verification. Animations respect CSL's motion setting and macOS Reduce Motion. Closing the window hides the view; pause the job to stop IO. Quitting CSL checkpoints active jobs.

## Validation

```sh
swift test --filter 'TransferEngineTests|FinderTransferPolicyTests|ReturnKeyTests|GlobeKeyMonitorTests|LayoutPrecisionTests'
```

To measure these paths with generated files in a temporary directory, run:

```sh
CSL_TRANSFER_BENCH=1 swift test -c release --filter TransferBenchmarkTests
```

Local Apple Silicon release timings (seconds, one run per case):

| Workload | Previous CSL (0d8943e) | Updated CSL | macOS API/tool |
| --- | ---: | ---: | ---: |
| Copy one 128 MiB file | 0.512 | 0.189 | 0.001 (FileManager) |
| Copy 1,000 files of 1 KiB | 5.503 | 1.764 | 0.152 (FileManager) |
| Extract one 128 MiB DEFLATE member | — | 0.317 | 0.270 (ditto) |

The copy comparison ran on the same local volume with clone support. Timings include CSL's journal and verification. The native copy comparison calls FileManager directly and does not add a checksum pass. Filesystem caches, volume type and file mix affect these numbers. Finder UI latency and transfers across drives were outside this measurement.

Optional offline UI fixtures (all data in the fixture is synthetic):

```sh
CSL_PREVIEW_DIR=/tmp/csl-previews CEP_EMOJI_PATH="$PWD/Resources/emoji.json" swift test --filter 'TransferPreviewTests|PickerPreviewTests'
```

For a live window, build with `./scripts/build.sh debug`, open `build/CSL.app`, and use the Transfers menu. Finder hotkeys, permission dialogs, actual volume removal and filesystem-specific behavior require a live macOS acceptance check.

## Shared appearance

`CSLDesign` supplies the launcher's palette, 9-point panel corners, 6-point selections, 4-point controls, restrained rim glow and pixel glyphs to both CSL and CEPKit. Transfer Studio uses Silkscreen throughout, the same bitmap icons and selection timing, segmented progress bars and a stepped throughput graph. Settings, clipboard rows, picker, setup controls and launch chrome use the same panel and control drawing helpers. Character content and native file/app thumbnails keep their original rendering.

The picker observes CSL's animation preference as well as system Reduce Motion. Selection feedback reuses a fixed layer and stops animations when motion is disabled. Transfer controls stay visible while details scroll, and its error view uses the same chrome. System-owned dialogs and menus retain macOS behavior.

## Permission recovery after an update

The updater preserves the installed signing certificate, validates the old designated requirement against the new bundle before replacement, and aborts when that certificate's private key is unavailable. It no longer silently changes a certificate signature to ad-hoc signing. An ad-hoc build still has version-specific identity, so macOS permission renewal may be necessary.

If Fn or Finder shortcuts stop after a signer change, re-add `/Applications/CSL.app` in System Settings → Privacy & Security → Accessibility and Input Monitoring. A stale enabled entry may refer to the previous signature. CSL's menu now shows the effective permission and Finder connection status. Open **BERECHTIGUNGEN & VERBINDUNGEN…** to check the input connection; the updater opens this view after repair. Finder automation is requested on file paste, as before.

Permissions cannot be granted by CSL itself. After granting them, input monitors reconnect on workspace/application activation and while the setup view refreshes. Fn events can fall back to genuine physical Fn transitions from the event tap when an attached HID device stops reporting; duplicate HID/tap transitions do not toggle twice. The picker can also be opened through the launcher command **emoji**, independently of Fn detection.
