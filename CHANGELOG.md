# Changelog

## 0.9.2 — 2026-12-13

- Collapse the floating transfer panel into a pixel ring with progress and remaining time. Click to expand it. The panel opens for warnings and closes on completion or cancellation.
- Cancel copying, moving or ZIP extraction from the status panel or transfer history. Already published items remain in place. Cleanup can be retried if the destination disconnects.
- Extract ZIP files with path checks, CRC32 and SHA-256 verification. Keep completed archive members when pausing.
- Improve Finder paste handling for ⌘V and ⌥⌘V. Stream large files to the destination with reusable buffers and pause when space for the transfer journal runs low.
- Run emoji searches off the main thread and discard stale results. Preserve the current clipboard if a saved image is unavailable and keep the previous search index if scanning fails.

## 0.9.0 — 2026-12-09

### Typing works again
- Activate the app when the launcher or the character picker appears. Current macOS no longer delivers keystrokes to a non-activating panel while another app owns the keyboard: the field showed a caret but every key went to the previous app.
- Retry focusing the search field once the window is key, and focus it whenever the panel becomes key, so a cold open cannot leave the field deaf.
- The character picker's field is editable again. Assigning the centred cell had reset the editability, so Fn opened the picker without accepting a query.

### Free space in the footer
- The launcher footer reads `1015.0 GB FREE · 12 RESULTS`, one decimal, using the capacity macOS reports for important usage.
- Hovering the readout highlights it with a pixel frame and an amber label; clicking opens a menu of mounted disks with their free space and the current choice ticked.
- The choice is stored in `settings.json` and restored on the next launch. A disk that is not mounted falls back to the startup disk until it returns. The readout refreshes every five seconds while the window is open.

### Transfers
- New transfer window with a queue, throughput graph and ETA. Copy or move files with destination checks, SHA-256 verification, metadata via `copyfile`, atomic publication and resumable journals.
- Finder integration through Accessibility: ⌘V copies and ⌥⌘V moves with CSL while native shortcuts keep working. Enable or disable it from the menu bar; without accessibility access CSL intercepts nothing.

### Shared design system and permissions
- Extract the appearance and view primitives into the `CSLDesign` module so the launcher and the picker share one implementation.
- Recover missing Accessibility and Input Monitoring permissions in place instead of failing silently.
- Add a privacy manifest and describe every collected value.

## 0.8.1 — 2026-11-11

### Local suggestions and keyboard flow
- Suggest matching process commands and configured website prefixes before entering their modes. Accepting a prefix only fills the input.
- Show matching prior web queries for the current provider from a bounded local history of successful searches. Typing sends no suggestion request to a server. Add a command to clear that history.
- Preview completions as a faint suffix. Right arrow at the end fills the selected completion; Enter performs the selected action. Native cursor movement inside the query stays intact.
- Make the first Tab select the first result in every mode, subsequent Tab move down, and Shift+Tab move back, with wraparound. Keep the input unchanged while browsing.
- Flush pending query edits for keyboard navigation, preserve selection across streamed batches, and respect queued Tab/Enter choices without executing stale rows.

### Command recognition and visual refinement
- Confirm newly recognized process and web-search prefixes with a brief tinted outline, soft field wash and travelling light. Argument edits and letter-case changes do not replay it.
- Reuse a fixed effect layer pool, remove transient effects on dismissal/clipboard mode/action execution, and respect the existing motion preference.
- Replace the repeating outer glow with a finite entrance and a restrained static rim.
- Refine the launcher with rounded layered surfaces, calmer selection cards, softer shortcut badges, clearer secondary text and contextual header labels.
- Soften prompt and execution pulses and keep native editing, cursor position, scrolling and undo intact.

## 0.8.0 — 2026-11-11

### On-demand task manager
- Type `stop` or `restart`, in any case, to list running user-facing apps; filter the list by typing an app name.
- Enter executes the first or selected result. Tab / Shift+Tab cycle through apps, including wraparound.
- Quit normally and wait for actual termination before restarting the captured app bundle. Refused/cancelled quits and a 30-second timeout report failure without force-quitting or starting a duplicate.
- Validate process identity before acting so stale results cannot affect a reused PID.
- Only enumerate apps on entering task mode and on workspace launch/exit events. Cache the list while typing; release it and its observers on exit. Normal search and hidden-launcher idle perform no task-manager polling or sampling.

### Inline prefixes
- Highlight command and website-search prefixes in the input with bold type, a tinted background and underline, while keeping the query in the normal text style.
- Use red for STOP, amber for RESTART and each configured website's tint for custom shortcuts, including user-added prefixes.
- Preserve native editing, text selection, undo and copy/paste. Prefix-only website queries show a search-term prompt.
- Keep process and website command results exclusive from files, aliases and graph mode. Reserve STOP and RESTART against new conflicting website shortcuts.

## 0.7.2 — 2026-11-04

### Web search shortcuts
- Type a configurable prefix, a space and a query (for example `GB Bilder von Hunden` or `T Despacito`) to open that search directly on the matching website.
- Ship defaults for Google, YouTube, Epidemic Sound, Google Images, X, Instagram, Facebook, Tidal, Spotify, YouTube Music, Amazon, Steam and Twitch.
- Manage prefixes and search URL templates in **Settings → KÜRZEL**; favicons are fetched automatically for new shortcuts.
- Show shortcut results with the site icon, a colour-framed prefix badge and the search query.

### Launcher
- Clicking outside the launcher or the character-picker panel now closes it and replays that first click to the app or control underneath. Clicks covered by a CSL window itself are not replayed. The character picker also keeps a close-only fallback when the event tap is unavailable, and Cmd+A selects its search text for immediate replacement.

### Text editing
- Add a standard Edit menu and a responder-chain Cmd+V fallback. Paste now works in every text field: launcher, settings, aliases, shortcut URL fields, character picker and modal prompts.

## 0.7.1 — 2026-10-26

### Aliases
- Add custom aliases to applications and files from the result context menu. Type an alias in the launcher to find the target immediately.
- Manage aliases in **Settings → ALIASSE**: add a target with the app/file picker, see its icon and path, and remove aliases.
- Aliases persist in `aliases.json`, match case-insensitively and reuse the normal app/file result identity so a target never appears twice.

## 0.7.0 — 2026-10-26

### Character picker (Fn / 🌐)
- Embed the CEP character picker as the `CEPKit` SwiftPM target, sharing CSL's single menu-bar icon, bundle identifier and launch-at-login item.
- Fn/Globe release opens a pixel panel above the text cursor; Fn+F1…F12 is ignored so brightness/media keys keep working.
- Search across 1,900+ emoji, 2,600+ symbols and 100+ kaomoji with English/German keywords, umlaut folding and transliteration.
- Recent/favorite tabs, skin tones, category rail, context menu and keyboard navigation.
- Insert instantly with Unicode `postToPid` events; the panel stays open until Fn, `Esc` or an outside click.
- Add CSL Setup & Permissions for Accessibility, Input Monitoring and the system Globe key.
- Keep the app name, bundle identifier, icon and menu bar item as CSL; no second process and no second tray icon.

## 0.6.3 — 2026-10-26

### Launcher
- Start native file drags after four points of movement in any direction, without waiting for table-row drag tracking.
- Use a compact, fixed icon/title preview and disable the return animation on failed or cancelled drops.
- Freeze result updates from mouse-down through drop, then resume the latest batch on cancellation. Dragging cannot trigger a double-click open or a previously queued Enter action.
- Publish existing file URLs and the legacy filename-list flavor eagerly for compatibility with media applications.
- Dismiss immediately after an accepted drop without an extra close animation or restoring focus over the destination.
- Pressing Enter while a query is still settling or searching now queues the open. As soon as the search completes, the first result opens automatically instead of requiring a second Enter. Editing, navigating or closing cancels the queued open.

## 0.6.2 — 2026-10-19

### Clipboard
- Add a persistent 30 MB clipboard history for text, links, images and files, with deduplication, pinning, filtering and source-app metadata.
- Embed the history directly in the launcher: the header clipboard button, `⌘⇧V`, the menu bar and the `CLIPBOARD HISTORY` command all switch the launcher into clipboard mode, using the same search field as a filter.
- Click a clipboard row or press `Enter` to copy it and automatically paste into the previously focused app. First use requests Accessibility permission; without it the item is still copied.

### Launcher
- Coalesce rapid query edits with a short settle window. The result list stays stable while typing instead of rebuilding for every letter, and stale-row actions stay blocked until the new query is displayed.
- The amber `>` prompt now gives a smaller pop and amber glow on every text edit, in a dedicated centre-anchored sublayer.
- Start apps, files and URLs asynchronously. The selected row turns green, presses in, shows a pixel “LAUNCHING” chase and a connected rectangular green frame with a uniform edge thickness. Three thin rectangular outline impulses radiate outward with ease-out while CSL waits for the launch to complete.

- Keep results visible across empty intermediate search batches; block actions on retained results from an older query.
- Track both index and Spotlight completion before reporting an empty search.
- Keep list height stable while results arrive, update unchanged rows in place, and avoid repeated entrance effects during rapid typing.
- Move the search placeholder up three scaled pixels for optical centering.

## 0.6.1 — 2026-10-19

- Add a CSL-only System / Always On / Off motion preference with visible effective status.
- Keep static pointer/hover feedback available when motion is reduced.
- Verify that animations are actually attached and visible, rather than only testing cleanup with macOS Reduce Motion enabled.

## 0.6.0 — 2026-10-19

- Replace the pixel-mask reveal with a short, interruptible zoom/lift/fade.
- Add pointer-following amber light, gliding hover/selection highlights, input light pulses and pooled click ripples.
- Give new results a subtle entrance and settings buttons tactile press feedback.
- Reuse a fixed effect layer pool, bound pointer processing and stop transient effects when hidden. Respect macOS Reduce Motion.
- Restore interaction effects when reopening during a close transition.

## 0.5.2 — 2026-10-19

- Route trackpad pinch through a native root-level magnification recognizer with indirect touch support, preserving search-field focus.
- Add immediate Google results for natural-language questions and explicit `g …` / `google …` searches. Enter opens the safely encoded query in the default browser; typing remains local.
- Add Google detection/encoding, search-mode and native pinch-handler integration tests.
- Add a reproducible universal Apple Silicon + Intel build option.

## 0.5.1 — 2026-10-19

- Add smooth pointer-anchored mouse-wheel zoom and direct trackpad pinch zoom.
- Support two-finger panning with native natural scrolling and momentum; preserve drag and AUTO controls.
- Cache graph paths, coalesce redraw work and defer feature refinement during navigation.
- Accelerate index matching and path exclusions without changing filtering/ranking rules.
- Stop cancelled scans and stale deliveries, coalesce streamed result bursts, and prepare loaded indexes off the UI thread.
- Reuse normalized ranking inputs and avoid redundant Spotlight candidate work.
- Verify gesture geometry, frame-rate-independent easing, exclusion parity and async cancellation.

## 0.5.0 — 2026-10-19

- Add an inline function viewer for `y=…`, `f(x)=…` and expressions containing x.
- Match the existing pixel theme with an amber curve, labeled grid and green numerical root/extremum markers.
- Add automatic framing, pointer-centered zoom, pan, coordinate inspection and reset controls.
- Compile bounded mathematical expressions without executing code; separate discontinuities and undefined domains.
- Add parser, viewport, discontinuity, calculator regression and launcher transition tests.

## 0.4.3 — 2026-10-19

### Launcher
- Inline calculator: arithmetic, parentheses, powers, percentages, factorial, scientific notation, constants and functions (`sqrt`, `sin`, `log`, `pow`, `min`/`max`, …) produce a coloured pixel `= result` badge directly after the query.
- The calculator badge has hover feedback (brighter border, glow, hand cursor, tooltip) and copies the formatted result on click or `Enter`, with a green confirmation flash.

## 0.4.2 — 2026-10-19

### Search
- Every likely file hit (prefix / word-start matches) is streamed into the result list as the index scan finds it — no fixed first-16 cut.
- New hits are inserted at their final ranked position immediately; a scrolled result list keeps its position instead of jumping back to the top.
- The first 7 files are written to the 30 MB cache only after the scan has fully finished, in final ranked order.

### Launcher
- A small bottom-right pixel activity ring plus a compact `SCAN 16,4K/71,2K` counter runs while the file index is being scanned.
- The ring swells in amber with a 0.7 s glow period. When the scan finishes, the result count flashes green and fades back to the normal grey.

## 0.4.1 — 2026-10-19

### Search
- Cache the first 7 visible file hits per query in a 30 MB in-memory LRU. Repeated searches show the first screenful immediately; scrolling fills the remaining results after the full index scan.
- Match localized app names (for example “Festplattendienstprogramm”) while keeping the canonical English app title in results.

### Launcher
- `⌘A` selects the whole search text so it can be replaced or deleted with Backspace.

## 0.4.0 — 2026-10-19

### Launcher
- Center the empty-query “TYPE TO SEARCH” placeholder vertically.
- Fixed-size pixel reveal without a cross-fade: opening spreads from the search bar, closing removes pixels from the outside in.
- Animation speed slider from 0,25× to 2,0× (default 1,00×), applied to the open/close reveal.
- `⌘,` opens Settings while the launcher is open; the menu bar item also shows the shortcut.

### Search
- New result rows get a small amber glow that fades out quickly; only newly added visible rows glow, existing rows stay untouched.
- Glow settings: on/off, intensity (default 0,55) and fade time (default 0,30 s).

### Docs
- Repository documentation is English-only (GitHub has no per-language README routing).

## 0.3.0 — 2026-10-18

### Launcher
- Resizable launcher: drag the glowing panel border or any corner to scale the entire interface — layout, fonts, icons, rows and glow.
- The panel stays centered while scaling and is clamped to the visible screen. The chosen scale is persisted.

### Documentation
- Repository documentation is now English-only (GitHub has no per-language README routing).

## 0.2.0 — 2026-10-18

First public release.

- License: Unlicense (public domain).

### Launcher
- Native `NSPanel` launcher with pre-warmed window, instant focus and a 25–35 ms show time.
- Global hotkeys: `⌘Space` and fallback `⌥Space` (Carbon, no Accessibility permission).
- Instant apps, websites and commands; custom folder index; live Spotlight results.

### Search & actions
- Quick Look for file results (`Space` again closes it; typing returns to the query).
- Single click selects, double click opens, `Enter` always opens, `⌘Enter` reveals in Finder.
- Context menu with Open, Show in Finder and Copy Path/URL.
- Drag & drop files, apps and website URLs out of the launcher.

### Live index & settings
- FSEvents watcher per indexed folder: new, changed, renamed and deleted files are reflected in ~1 s.
- Event-ID catch-up after relaunch and automatic full rescan when macOS drops events.
- Folder indexing with progress bar, exact percentage, current item and ETA.
- Ignore folders and file extensions; add websites with favicons fetched in the background.
- Smart local ranking: match tiers, frequency, recency, query affinity, time of day and folder context.
- Ranking reset in Settings → General; all learning stays local in `ranking.json`.

### Design
- Silkscreen pixel UI, notched borders, hard shadows and an animated amber glow at 0% idle CPU.
- Custom app icon, pixel glyphs and native app/file icons.

### Known limitations
- Ad-hoc signed, not notarized.
- Spotlight must be enabled for files outside indexed folders.
- Login item requires CSL in `/Applications`.
