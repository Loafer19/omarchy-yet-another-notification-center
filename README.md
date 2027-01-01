# Yet Another Notification Center

Omarchy bar widget: notification history, trash, sounds, and auto-hide.

![History tab](preview.png)

- **History**: search (`/`), urgency chips, DND, auto-hide, dismiss to trash
- **Trash**: search (`/`), restore or empty; kept for the days set in Settings
- **Settings**: General, Sound (Play per clip), Apps

| Trash | Settings |
| --- | --- |
| ![Trash tab](docs/trash.png) | ![Settings tab](docs/settings.png) |

Works alongside Omarchy's own notifications (leave them enabled): it reads
their files and drives them through `omarchy-shell notifications`. Disable
any other notification-center widget first, or you get two bells.

Contents: [Requirements](#requirements) · [Omarchy versions](#omarchy-versions) ·
[Install](#install) · [Usage](#usage) · [Settings](#settings) ·
[Development](#development) · [Changelog](#changelog) · [Remove](#remove)

## Requirements

Omarchy 4.0.x, 4.5 or 4.6 with its notifications and `omarchy-shell`. Most
of these ship with Omarchy; Arch package in brackets.

Required:

- `bash`, coreutils (`timeout`, `realpath`, `stat`, `date`, `head`), `awk`, `sed`, `grep`
- `jq` [jq] — the store is JSON
- `flock` [util-linux] — locks the store
- `inotifywait` [inotify-tools] — follows new notifications (`watch` exits without it)

Optional — the feature is skipped or shows an error without it:

- `file` [file] — check notification icons/images before copying them
- `magick` [imagemagick] — shrink large image previews; on 4.5+ also turns
  inline notification pictures into PNGs
- `busctl` [systemd], `dbus-send` [dbus], `awk` — on 4.5+, notification pictures (see below)
- `pw-play` [pipewire-audio] + freedesktop sounds [sound-theme-freedesktop],
  or `canberra-gtk-play` [libcanberra] — notification sounds
- `wl-copy` [wl-clipboard] — Copy
- `xdg-open` [xdg-utils] — open a notification's picture
- `omarchy-hyprland-focus-app` (Omarchy) — click a row to focus the app

## Omarchy versions

Works with both notification engines; the plugin picks one from the files
Omarchy writes, and looks again while it finds the old one (Omapager writes
nothing before its first notification).

- **Omarchy 4.0.x** — copies each notification, pictures included, into its
  own history. Nothing changed here.
- **Omarchy 4.5 and 4.6 (Omapager)** — reads the engine's `live.json` /
  `history.json` / `quiet.json` under `~/.local/state/omarchy/notifications/`.
  Since 4.5 only full-bar plugins may use Omarchy's notification service, so
  this bar widget never asks for it; everything goes through those files and
  `omarchy-shell notifications`:
  - **Do Not Disturb** shows what `quiet.json` says and is switched with
    `setDnd`.
  - **Auto-hide** gives every toast its own clock and dismisses the stack
    (`dismissAll`) once all of them ran out; it waits while the stack is
    expanded under the pointer or keyboard.
  - **Pictures**: Omapager's files keep none, so the plugin saves them off the
    session bus as notifications arrive (`backend.sh bus`, which runs
    `busctl monitor --json`, one typed message a line, so a notification's
    own text can never pass for another message): inline image data or an
    image file, scaled to 512 px at most, even when Do Not Disturb lets the
    toast go at once. Pictures over the limits are skipped (inline: 4096 px a
    side, 4 MiB of rows; stored files: 8192 px a side, 25 megapixels); the
    few waiting in a scratch folder are capped and deleted as soon as they
    are used or dropped. Only pictures are written; the text stays in
    Omapager's files. Off with *Show
    pictures*. Screenshot previews come from Omarchy's click command, as
    on 4.0.
  - **Links**: the first web address in the text, else the site a browser
    notification came from. With *Auto* clicks, a row whose app can't be
    focused opens it.
  - **Click**: a History row never acts on a toast. Omapager can only
    click "the newest toast" (`invokeLast`), not one picked by key, so a
    click could run a newer notification's action; the plugin does not call
    it. Clicking focuses the sender's app (or opens the row's link or
    picture).

  Limits: a picture is only saved while the bar widget is loaded; an
  in-place update keeps the first picture; auto-hide never closes one toast
  on its own (the CLI picks toasts by their text, which would put
  notification text on a command line), so a new toast keeps older ones up
  until its own time runs out; the sender's own buttons are not offered (a
  click only focuses the app); verification-code
  notifications are stored only as Omarchy's placeholder, with no picture or
  link; the plugin never runs Omarchy's `--action` commands.

## Install

```sh
omarchy plugin add https://github.com/Loafer19/omarchy-yet-another-notification-center.git --enable
```

## Usage

Click the bell to open the panel; right-click it to toggle Do Not Disturb.

| Key | Does |
| --- | --- |
| **Tab** | next tab |
| **h** / **l** | previous / next chip (on a Settings row: change its value; on a History stack: fold / open it) |
| **j** / **k** | next / previous row |
| **Enter** | open the row (a folded stack: open the stack), restore it (Trash) or change the setting |
| **x** | move to Trash (History; a folded stack goes as a whole) or delete for good (Trash) |
| **/** | search History or Trash |
| **Esc** | end the search, cancel Empty trash, or close |

**Clear and search.** In History, *Clear* moves notifications to Trash. With
an urgency filter or a search, it moves only the matching notifications; with
neither, it moves all of them. Search matches app, title and text in both
History and Trash, and switching tabs ends the search. End a Trash search with
**Esc** before emptying Trash.

**Stacks.** Notifications that arrive one after another from the same app
fold into one card in History, with a *N more* chip. Open a stack with the
chip, Enter, **l**, or by resting the pointer on it; fold it with *Fold* or
**h**. Stacks fold again when the panel closes. Turn them off with *Stack by
app* in Settings.

**Unread mark.** *Unread mark* in Settings picks what the bell shows while
something is unread: a dot (default), the count, the bell highlighted, or
nothing. All four work on horizontal and vertical bars (on a vertical bar the
count stops at 9+).

Move the bell to another bar section:

```sh
omarchy bar move yoyo.notification-center --section right
```

## Settings

Change settings in the panel's **Settings** tab. They are stored in one place:

```
~/.local/state/omarchy/yoyo.notification-center/settings.json
```

Everything reads and writes that file through the plugin's backend
(`scripts/backend.sh settings-get` / `settings-set`), which fills in defaults
and clamps values using `defaults.js` (shared with the QML). The widget has no
settings in Omarchy's own widget-settings dialog — values there would be a
second copy. You may edit `settings.json` by hand; invalid or out-of-range
values fall back to the defaults in `defaults.js`.

## Development

```sh
tests/run.sh
```

Checks the vendored UI kit, runs the Model.js tests with Node and the
backend tests against a temporary store (your notifications are never
touched). `tests/autohide.sh` runs the real service in Quickshell (`qs`,
offscreen) against fake Omapager files and a fake `omarchy-shell`, and times
auto-hide; `tests/omapager.sh` checks archiving, Do Not Disturb and clicks
the same way, `tests/bus.sh` feeds crafted bus messages to the picture parser and
checks its limits and scratch cleanup, and `tests/bus-e2e.sh` and
`tests/capture.sh` send real notifications (pictures, over-limit pictures,
forged text, a secret, DND) to a 4.5-like server on a private D-Bus and check
what the bus helper saves. Also needs `node`.

Layout:

- `Service.qml`: the store the bar and panel share (entries, DND,
  settings, engine); its parts live in `service/` (actions, auto-hide,
  live.json, settings, watcher).
- `BarWidget.qml`, `Panel.qml`: the bell and the panel; panel parts in
  `components/`.
- `Model.js` (rows, settings, links), `Nav.js` (keyboard cursor),
  `defaults.js`: pure logic, tested by `tests/model.test.js`.
- `scripts/backend.sh`: the store on disk; one module per job in
  `scripts/lib/` (store, legacy and omapager ingest, images, watch,
  settings, sound, bus pictures), jq programs and the bus parser
  (`bus.jq`, `bus-spool.awk`) beside them.
- `vendor/yoyo-ui`: the shared [omarchy-yoyo-ui](https://github.com/Loafer19/omarchy-yoyo-ui)
  kit. Don't edit it here; `tools/sync-ui.sh` updates it and
  `tools/sync-ui.sh --check` (part of `tests/run.sh`) checks it.

Lint (both clean): `qmllint` on the plugin's own `.qml` files, and
`shellcheck -x scripts/backend.sh`.

CI (`.github/workflows/ci.yml`) runs `tests/run.sh` on Ubuntu for every push
and pull request; the tests that need `qs` or a session bus skip there.

The screenshots (`preview.png`, `docs/*.png`) are rendered offscreen with
invented notifications: `tools/render-previews.sh` (needs `qs`, `jq`,
`magick` and the Omarchy shell) runs the real service and panel on a
throwaway store from `tests/preview/fixture.sh`, so your own history is never
read. The offscreen `KeyboardPanel` stand-in and the render plumbing come from
the vendored yoyo-ui kit (`vendor/yoyo-ui/preview/`).

## Releasing

Releases are automatic. To ship a change: bump `version` in `manifest.json`,
add a `## vX.Y.Z` section on top of [CHANGELOG.md](CHANGELOG.md) (move the
`## Unreleased` entries into it) and merge to `master`.
[`release.yml`](.github/workflows/release.yml) then tags that commit `vX.Y.Z`
and publishes a GitHub release with the section as its notes. A push whose
version is already tagged releases nothing, and nothing is tagged by hand.

## Changelog

See [CHANGELOG.md](CHANGELOG.md) and the
[Releases](https://github.com/Loafer19/omarchy-yet-another-notification-center/releases) page.

## Remove

```sh
omarchy plugin remove yoyo.notification-center
rm -rf ~/.local/state/omarchy/yoyo.notification-center
```

## License

MIT — see [LICENSE](LICENSE).
