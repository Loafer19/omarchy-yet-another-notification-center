# Changelog

## v1.8.2

Security: notification pictures are saved only when the redaction decision for the exact notification revision is known. Follow-up to the marketplace review (omacom/omarchy-plugin-marketplace#20435, Medium). Thanks to @HANCORE-linux.

- Bus pictures: each picture is tied to a fingerprint of the app, summary and body of the Notify call it came with. Sharing a notification ID and being within 30 seconds is no longer enough. Replacements invalidate pictures that are still waiting, and pictures with missing fingerprints or ambiguous matches are dropped.
- Ingest and `capture`: the current live and history records are checked together with the archived and trashed records, because Omapager can replace a notification in place. Pictures whose notification is not yet known wait only on tmpfs.
- Omarchy 4.0: redacted notifications no longer save pictures, icons or previews either.
- Update, then restart the shell once so the bus helper restarts with this version.
- Tests: `tests/revisions.sh` covers replacement notifications in both arrival orders, ambiguous matches, keyed captures and legacy notifications.

## v1.8.1

Security: notification pictures are no longer written to the persistent store before redaction is checked. Reported in the marketplace review of 1.8.0 (omacom/omarchy-plugin-marketplace#20435, Medium). Thanks to @HANCORE-linux.

- Bus pictures (`scripts/lib/bus.sh`): a picture off the session bus waited in `captures/bus/` in the store until its row was archived, and redaction was only checked then. If no matching row was ever processed, a private picture stayed on disk until it was pruned. Such pictures now wait in a private folder on tmpfs (`$XDG_RUNTIME_DIR`, else `/dev/shm`), together with the helper's scratch files, and are copied into `images/` only for an archived row that is not redacted. A redacted row's picture is deleted at once, and a picture nobody claims expires in memory.
- `capture` (`scripts/lib/omapager.sh`): a picture whose row is not archived yet was copied into `images/` before anything could tell whether the row would be redacted. It now waits in the same tmpfs folder until ingest archives the row and decides. A staged file that is not a picture is still refused and deleted right away.
- Update from 1.8.0 or earlier: bus pictures and scratch folders an older version left in `captures/` are removed, and staged `captures/KEY.png` files are moved to the tmpfs folder, on the next sync or helper start.
- Without a tmpfs, pictures that are not yet checked are dropped instead of written to disk, and the bus helper does not start.
- Tests: `tests/redaction.sh` (bus picture with no matching row, row archived after the picture, redacted rows before and after it, `capture` before ingest, helper killed with SIGKILL, leftovers of an older version, no tmpfs).

## v1.8.0

- Clear in History respects the urgency filter and the search: it moves only matching notifications to Trash, including those in folded stacks (`backend.sh clear --selected`). With no filter, it still moves all of History (#3, reported by @ttk).
- Trash can be searched with **/**, like History: app, title and text. Switching tabs ends the search. *Empty trash* is disabled while a Trash search is applied, so it can't delete hidden entries (#2, requested by @ttk).
- Tests: filtered Clear and Trash search in `tests/model.test.js`, selective clearing in `tests/backend.sh`.

## v1.7.2

Security: the bus picture path now keeps D-Bus message framing, deletes what it drops and bounds image sizes on both import paths. Reported in the marketplace review of 1.7.1 (omacom/omarchy-plugin-marketplace#16617, three Medium findings). Thanks to @HANCORE-linux.

- Attribution (`scripts/lib/bus.awk`, removed): the helper read `dbus-monitor`'s display text, where a notification's own summary or body could imitate another message and tie a picture to the wrong notification. It now runs `busctl --user monitor --json=short`, one typed JSON object per D-Bus message, checked by `scripts/lib/bus.jq`: a Notify counts only with the exact `susssasa{sv}i` signature and a typed `image-data` / `image-path` hint, an answer only from the notification server's own name, and text is never read for structure.
- Scratch files (`scripts/lib/bus.sh`): a picture that is not claimed, replaced, refused or too old is deleted at once (pending list capped at 16, 60 s wait); hex spooled by `scripts/lib/bus-spool.awk` is capped at 8 files and deleted as soon as it is used; stale scratch files are swept every event; `captures/bus/` keeps the newest 64.
- Size limits, bus path (`bus_png`, `bus.jq`): 8 bits, 3 or 4 channels, at most 4096 px a side, a rowstride of the row plus at most 256 bytes, rows times stride at most 4 MiB, and a byte count that fits the rows, all checked before anything is converted; ImageMagick runs with area, memory and map limits.
- Size limits, every stored picture (`image_bounds_ok` in `store_image`, used by the Omapager capture, image-path, preview and legacy paths): dimensions are read without decoding and a picture over 8192 px a side or 25 megapixels is not kept. Without `magick` only PNG and GIF can be measured, so a jpeg or webp is not kept then (pictures already needed `magick` for the inline path).
- Requires `busctl` (systemd) and `awk` instead of `dbus-monitor`. Update, then restart the shell once so the helper restarts.
- Tests: `tests/bus.sh` (crafted messages: framing, injected text, every limit, spool cap, pending list and scratch cleanup, `bus_png`, `image_bounds_ok`), `tests/bus-e2e.sh` (the helper on a private bus, no Quickshell), and `tests/capture.sh` gained over-limit, forged-text and 900-megapixel cases.

## v1.7.1

Security: a click on a History row can no longer run another notification's action. Reported in the marketplace review (omacom/omarchy-plugin-marketplace#16617, Medium: `components/RowOpener.qml` and `Service.qml` handed the click to Omapager's `invokeLast` without the row's key; if a newer toast arrived before the call, that toast's action ran). Thanks to @HANCORE-linux.

- Omapager's CLI has no key-bound click (`invokeLast` always takes the newest toast), so the plugin does not use it any more: `Service.invokeLive()` and its use in `RowOpener.activateAt()` are gone. Clicking a row (*Auto* and *Focus the app*) now focuses the sender's app, or opens the row's picture or link; it never acts on a live toast. Checked every other call site: auto-hide (`dismissAll`) and Do Not Disturb (`setDnd`) take no row and stay.
- The sender's own default action is no longer run from the panel (it only ran for the newest toast, on Omarchy 4.5+). *Clicking a notification* already said "Never runs the sender's command"; now that holds on every engine.
- Tests: `tests/model.test.js` fails if any plugin source mentions `invokeLast` or a live-toast click, and if `RowOpener.qml` talks to the shell CLI; `tests/omapager.sh` checks the service has no click path and the fake CLI never sees `invokeLast`.

## v1.7.0

- History stacks: notifications in a row from one app fold into one card with a *N more* chip, the next card peeking out under it. Open a stack with the chip, Enter, **l** / Right, or by resting the pointer on it (450 ms); fold it with *Fold* or **h** / Left (the cursor goes back to its head). Rows of an open stack sit indented under the head. Stacks fold again when the panel closes and stay open when a new one from the same app arrives on top.
- Trash on a folded stack (**x** or the row's trash button) moves the whole stack (`Service.dismissMany`, one `dismiss` after another, then one reload).
- The History count still counts notifications, not cards.
- New setting *Stack by app* (`groupByApp`, on by default) turns stacks off.
- *Unread mark* lists Dot, Count, Highlight the bell and None (stored values unchanged; Dot stays the default). README documents all four on horizontal and vertical bars.
- Previews show a folded stack and the new setting.
- Tests: `Model.stackRows` / `stackHeadIndex` / `setStackOpen`, Left/Right on a History row, the new setting and badge labels.

## v1.6.0

Omarchy 4.5 and 4.6: works without Omarchy's notification service. Since 4.5 only full-bar plugins may use it, so this bar widget got none (`firstPartyServiceFor` / `serviceFor` return null); the plugin fell back to guessing, showed Do Not Disturb from the 4.0 file and saved no pictures. Found on Omarchy 4.6 (the watcher ran as `watch auto`).

- Engine picked from the files Omarchy writes (`backend.sh engine`), looked at again every 15 s while they say 4.0.
- Do Not Disturb shows what `notifications/quiet.json` says and is switched with `omarchy-shell notifications setDnd`.
- Auto-hide reads the toasts from `live.json`, gives each its own clock and dismisses the stack (`dismissAll`) once all ran out; it waits while the stack is expanded. It never closes one toast on its own: the CLI picks toasts by their text, which would put notification text on a command line.
- Pictures are saved off the session bus: `backend.sh bus` runs `dbus-monitor` on Notify calls, turns inline image data into a PNG (`magick`) or copies the image file, and hands it to the archived row by its notification id (new `oid` field). Only pictures are written. Needs `dbus-monitor`; off with *Show pictures*.
- Clicking the row of the newest toast still on screen clicks the toast (`invokeLast`). The sender's other buttons are no longer offered.
- Vertical bars: the badge sits by the bell and the count stops at 9+.
- Clears the marketplace check `third-party-service-restricted`; the bar widget mentions vertical bars, so `bar-widget-no-vertical-support` is gone too.
- Removed: the service lookups, the in-panel picture capture (`LiveToasts`, the bar's capture host) and the 4.0 `popupModel` path, which a bar widget cannot reach either.
- Tests: `tests/autohide.sh` and `tests/omapager.sh` run against fake Omapager files and a fake `omarchy-shell`; `tests/capture.sh` checks the bus helper on a private D-Bus, including a padded RGB picture.

Also:

- The changelog moved here from the README (full notes per version, as on the Releases page).
- Releases are cut automatically from the version in `manifest.json` and this file (`.github/workflows/release.yml`); see the README.
- Preview rendering uses the shared kit vendored in `vendor/yoyo-ui/preview/` (omarchy-yoyo-ui v0.4.0): the offscreen `KeyboardPanel` stub and the render helpers are no longer copied into `tests/preview/`.

## v1.5.4

- Security: Copy now hands the notification text to `wl-copy` on stdin instead of its command line. Before, the text sat in `wl-copy`'s argv, and its background clipboard owner kept it in `/proc/<pid>/cmdline`, readable by other local users. Thanks to @HANCORE-linux for the report in the marketplace review (omacom/omarchy-plugin-marketplace#12935).
- `ActionRunner.run()` / `Service.run()` take an optional stdin input (written once the process starts, then stdin is closed); no shell wrapper, nothing user-supplied in argv. "Copied" still shows only after `wl-copy` succeeds.
- New test `tests/stdin.sh`: the real Copy path in Quickshell against a stub `wl-copy` that records argv and stdin.

## v1.5.3

- Fix: "IpcHandler ... registered but will not be used" warnings on multi-monitor setups. The bar builds the widget once per monitor, so the `yoyo.notification-center` IPC target was registered once per bar.
- The target now lives in `Service.qml` (loaded once); `open` / `close` / `show` / `hide` / `toggle` go through the shell and open the panel on the focused monitor.

## v1.5.2

### Shared UI
- omarchy-yoyo-ui v0.3.0: `Theme.hairline` / `icon` / `buttonFill` / `panelNarrow` from the shared kit; four qmllint disables dropped.

### Marketplace readiness
- The screenshots (`preview.png`, `docs/trash.png`, `docs/settings.png`) are rendered offscreen by `tools/render-previews.sh` from invented notifications in a throwaway store (`tests/preview/fixture.sh`). Your own history is never read.
- CI (`.github/workflows/ci.yml`) runs `tests/run.sh` and ShellCheck on every push and pull request. The tests that need `qs` or a session bus skip there.
- The backend tests use a real PNG even without ImageMagick.
- README: License section, preview/CI notes, 1.5.2 changelog entry.

No behaviour change.

## v1.5.1

### Code quality (no behaviour change)
- Backend split into `scripts/lib` modules (common, images, legacy, omapager, store, watch, settings, sound, seed) with short functions; jq programs in `scripts/lib/*.jq`.
- `Service.qml` split into `service/` components; `Panel.qml` split into `components/` (RowList, SettingsList, HistoryBar, TrashBar, RowOpener).
- Keyboard cursor and setting nudges are pure JS (`Nav.js`, `Model.settingNudge`) with tests; new backend error-path tests.
- Theme font tokens everywhere; qmllint clean (35 → 0) and ShellCheck clean.

### Visual
- The History and Trash header rows line up flush with the tabs, chips and cards.
- Empty lists get a subtitle that says what to do next, like the other yoyo plugins.

### README
- Screenshots, a key table, the plugin layout, requirements and a changelog.

## v1.5.0

### Omarchy 4.5 (Omapager) support

The plugin now detects the notification engine at startup and works with both Omarchy 4.0.x and 4.5.

- **History on 4.5**: archives from Omapager's `live.json` / `history.json` (each row once). Auto-hide closes toasts through the engine and waits while you hover the stack. Do Not Disturb follows the engine's own switch.
- **Pictures**: Omapager's files keep none, so the plugin saves a toast's picture the moment it arrives. That covers inline image data and image files (browsers delete theirs on close), scaled to 512 px at most, and works under Do Not Disturb too. *Show pictures* off turns this off. Screenshot previews come from Omarchy's click command, as on 4.0.
- **Links**: rows keep the first web address in the text, or else the site a browser notification came from. With *Auto* clicks, a row whose app can't be focused opens that link.
- **Actions**: while the toast is still up, clicking its row (*Auto*) runs the sender's default action. Actions can't outlive their notification.

Limits: pictures are only saved while the bar widget is loaded. An in-place update keeps the first picture. Verification-code notifications stay Omarchy's redacted placeholder, with no picture or link. Omarchy's `--action` commands are never run.

4.0.x behaviour and rendering are unchanged.

Tests: new offscreen suites against a fake Omapager (`tests/omapager.sh`) and against a real notification server on a private D-Bus (`tests/capture.sh`).

## v1.4.0

#### Fixes
- **Auto-hide works per toast.** Each toast now hides `autoHideMs` after it appears or last changes. Before, one timer covered the whole stack and restarted on every new toast, so a steady stream kept old (even critical) toasts up, and a toast that was replaced or edited could vanish almost immediately. Toasts are now *expired*, not *dismissed*, so senders are no longer told you closed them. The fallback for Omarchy builds without the toast API now also starts when no sound plays (sound off, or muted in Do Not Disturb).
- **Settings could not be switched off.** Play a sound, Show body, Show preview and Mute in DND ignored `false`. Fixed, and invalid values fall back to the default.
- **Empty Trash really deletes the trashed pictures** (the image scan never matched before).
- **No more leftover `inotifywait` processes.** The history watcher used to survive every shell restart. It now dies with the backend (`setpriv --pdeathsig`, with a fallback guard), and the backend exits if the shell that started it is gone.

#### Changes
- **Settings live only in the panel's Settings tab** (stored in `~/.local/state/omarchy/yoyo.notification-center/settings.json`). They are no longer in Omarchy's widget settings dialog. Values you changed there were already copied to the panel by 1.3.x, so nothing is lost.
- **Every action is checked.** Dismiss, restore, clear, Empty Trash, settings, copy, opening a picture, DND and the toast fallbacks report failures in a footer at the bottom of the panel instead of failing silently. A refused action brings the rows back, and writes never drop data when a step fails.
- **Pruning is much faster.** It makes one pass per file instead of one per line: 1000 rows over the limit take 0.07 s instead of 2.2 s, with byte-identical results.
- Uses the shared omarchy-yoyo-ui v0.2.0. Empty Trash asks for a second click to confirm.

#### Development
- `tests/run.sh` runs:
  - unit tests (`tests/model.test.js`)
  - backend fixture tests (`tests/backend.sh`, temp HOME, your data untouched)
  - prune tests checked against the 1.3.1 implementation (`tests/prune.sh`)
  - a live auto-hide test of the real service in offscreen Quickshell (`tests/autohide.sh`)
- The README lists the runtime dependencies and how to run the tests.

## v1.3.1

- Uses the shared [omarchy-yoyo-ui](https://github.com/Loafer19/omarchy-yoyo-ui) v0.2.0 (vendored, was v0.1.0).
- "Empty trash" uses the `HeaderChip` confirm mode (click, then "Confirm?" within 4 s) instead of a local timer.
- Empty states use `EmptyState.fitContent`.

## v1.3.0

- Fix: theme colors now resolve (qualified `Commons.Color`), previously status colors could be undefined.
- Uses the shared [omarchy-yoyo-ui](https://github.com/Loafer19/omarchy-yoyo-ui) v0.1.0 (vendored): Theme, ChipRow, HeaderChip, EmptyState. Colors and font follow the bar via Theme.
- ~215 lines of duplicated UI code removed.

## v1.2.6

Stabilize DND and History retention.

- DND no longer flickers: one source of truth via `notifications.json` FileView (no CLI poll race)
- `displayLimit` is Keep in History — older cards move to Trash instead of staying hidden in the archive
- Clear / Empty trash stay visible when empty (disabled)
- Empty trash is two-step: **Confirm?** in danger red, then permanent delete (Esc / wait / tab change cancels)
- Clear stays one click (recoverable via Trash)

## v1.2.5

Keep DND, auto-hide, and history working after the plugin sandbox.

- DND toggle/read via `omarchy-shell notifications` and `notifications.json`
- Auto-hide toasts via `dismissAll` (critical included)
- History/trash newest-first by timestamp
- Copy body on the row; keep the panel open with "No window" when focus fails
- History list no longer hangs once the archive is larger than the display limit

## v1.2.4

Share defaults, sounds, and limits from one file.

- `defaults.js` is the source for QML and the store script
- One filter chip row for History and Settings
- Lists bind JS arrays directly instead of copying into ListModel

## v1.2.3

Harden the archive against notification-controlled paths.

- Play only the curated freedesktop sounds (no path walking)
- Copy jpeg/png/webp/gif into the plugin store; never keep or xdg-open the sender's original file
- Allowlist settings keys, clamp limits, and require safe history keys
- Keep the watcher loaded across shell reloads

## v1.2.2

Force Text.PlainText on notification-controlled strings.

App, summary, glyph, and per-app setting labels no longer go through Qt rich text.

## v1.2.1

Shorter README in the Omarchy plugin layout.

- Install, Usage, Configure, Remove
- Keep the preview, tabs, and keybindings

## v1.2.0

Settings, timestamps, and a quieter chrome.

- Omarchy dropdowns and number fields (General / Sound / Apps)
- Short sound list with Play
- Clock on the card; date when it is not today
- Trash keep-days from Settings
- Full-height delete/restore strip
- Header chips that do not flicker

## v1.1.0

Urgency chips and a widget that actually loads.

- Filter Critical / Normal / Low
- Stripe and sound per urgency
- Fix IpcHandler import so the bell appears on the bar

## v1.0.0

History, trash, sounds, and auto-hide — on Omarchy's own daemon.

- Searchable history beyond the last ten toasts
- Recycle bin
- Auto-hide every toast, including critical
- Sounds and per-app overrides
- Unread mark on the bar bell
