# AGENTS.md

## This plugin: Library Overrides

Overrides how albums, artists and genres appear in the LMS library, without touching tags.
There are three levels: album (album artist, composer, genre), artist or genre (rename / merge)
and library-wide (ignore artist sort tags). Overrides are stored in prefs and re-applied after
every scan. See README.md for the user view, including why overrides are needed.

| File | Role |
| --- | --- |
| `plugin/Plugin.pm` | Server: "Library overrides…" in album, artist and genre info menus (suggestions, search, confirm, remove), add/remove overrides, re-apply on `rescan done`, `libraryoverrides items` query (the genre menu for apps) |
| `plugin/Apply.pm` | Shared: album overrides (stable album keys, SQL for move/snapshot/restore), `applyAll` (all levels), `hideIfEmpty`, `resetSortNames` |
| `plugin/Artists.pm` | Shared: artist overrides (rename / merge), `applyOverride`, `merge` (re-points every reference, then deletes), snapshot/undo |
| `plugin/Composers.pm` | Shared: album composer overrides (replace role 2 on the album's tracks outside works), `syncAlbums` (album composer rows from its tracks), snapshot/restore |
| `plugin/Works.pm` | Shared: work composer overrides (LMS 9 `works`): move a work to another composer everywhere, merging same-title works; snapshot/undo |
| `plugin/Genres.pm` | Shared: album genre overrides (replace `genre_track` rows), genre overrides (rename / merge), snapshot/undo, deletes emptied genres |
| `plugin/Overrides.pm` | Shared: prefs storage (`plugin.libraryoverrides`: `albumOverrides`, `composerOverrides` and `albumGenreOverrides` keyed by album key, `workOverrides` keyed by `Works::key` (md5 of titlesearch + original composer), `artistOverrides` keyed by `artist:<name>`, `genreOverrides` keyed by `genre:<name>`, `ignoreSortTags`). Only the server writes, and flushes at once |
| `plugin/Importer.pm` | Scanner: post-scan importer (weight 95) that calls `applyAll` |
| `plugin/Settings.pm` | Settings page: why, album (all kinds), artist and genre override tables with Remove, library-wide setting, re-apply |
| `t/smoke.pl` | End-to-end test of every override level, wipe+rescan, online `extid` albums, Material-style (`menu:1`) requests, settings page |
| `t/music/` | Fixture library (~200-byte FLACs) |
| `t/insert-online-album.pl` | Inserts or resets an album the way online importers store it (`extid`, `spotify://` URLs) |

Invariants:
- `Apply::moveAlbum` must be idempotent (it returns 0 when there's nothing to move), because
  both the scanner importer and the server's `rescan done` hook call it.
- It only touches roles ARTIST/ALBUMARTIST/TRACKARTIST (1/5/6), and only rows of the
  album's current album artist(s). `Composers::apply` only touches role COMPOSER (2).
  `Composers::apply` and `Genres::setAlbumGenre` are idempotent too.
- `applyAll` order: artist, genre, work composer, album artist, album composer, album genre,
  library-wide. Album composer overrides only touch tracks with `work IS NULL`
  (`Works::noWorkSql`); work overrides only touch tracks in the work.
- LMS files a work by `titlesearch` + composer id (`Slim::Schema::_createWork`, first
  COMPOSER), and only for tracks in "my classical genres" by default. The `works` query
  lists a work only if its tracks credit the work's composer, so keep both in step. An
  album artist's or composer's target name is resolved through the artist overrides
  (`Artists::resolveName`), an album genre through the genre overrides (`Genres::resolveName`).
- LMS files tracks under a genre by `namesearch` (case and accents ignored, and "&" and
  "-" dropped), so "Punk-Rock" and "Punk Rock" are already one genre. Genres left with no
  tracks are deleted, or LMS would still list them.
- Names in prefs and in SQL are UTF-8 **bytes** (LMS's DBI handle has no `sqlite_unicode`).
  `Overrides` turns names YAML loaded as characters back into bytes. Decode only for
  display (`_show`), and encode user input (`_input`).
- `PRAGMA foreign_keys` is on in the server only. The scanner runs the pragma inside an
  open transaction, where SQLite ignores it. So never rely on `ON DELETE CASCADE`: delete
  dependent rows yourself (see `Genres::_delete`). In the server `works.composer` cascades
  when a contributor is deleted, so re-point references before deleting one.
- Never store row ids in overrides. Use names, MBIDs, `extid` or URLs.
- When testing menus with `albuminfo items`, look the item id up by name each time:
  the album menu's item positions change after a move.

---

Guide for AI coding agents (and humans) working on this Lyrion Music Server (LMS) plugin.
`CLAUDE.md` and `.github/copilot-instructions.md` point here. Keep this file up to date when
you learn something non-obvious about LMS.

## What this is

A third-party plugin for [Lyrion Music Server](https://lyrion.org) (formerly Logitech Media
Server / Squeezebox Server), written in Perl. LMS loads it from
`<cachedir>/InstalledPlugins/Plugins/<Name>/` as the package namespace `Plugins::<Name>::*`.
LMS source: <https://github.com/LMS-Community/slimserver>. Read it; it is the only complete API
reference. `scripts/lms-checkout.sh` clones it to `.lms/slimserver` (gitignored).

## Layout

```
plugin/                 Everything that ships in the release zip (zip root = this dir)
  install.xml           Manifest: id (UUID), module, importmodule, version, minVersion, optionsURL
  Plugin.pm             Plugins::<Name>::Plugin. Server-process entry point (initPlugin)
  Importer.pm           Plugins::<Name>::Importer. Scanner-process entry point (optional)
  Settings.pm           Web settings page handler (Slim::Web::Settings subclass)
  strings.txt           Translations. TAB-indented. See "Strings"
  HTML/EN/plugins/<Name>/settings/basic.html   Template Toolkit settings page
repo.xml                Repository file users add to LMS; updated by the release workflow
scripts/                Dev tooling (not shipped)
t/smoke.sh              Optional plugin-specific checks run by scripts/smoke-test.sh
t/music/                Optional test library (tiny tagged audio files) for the smoke test
docs/lms-api-cheatsheet.md   Where to find things in the LMS source
```

## Commands

| What | Command |
| --- | --- |
| First-time setup of a new plugin from the template | `scripts/init.sh MyPlugin --author "Name" --repo owner/repo --desc "..."` |
| Static checks (`perl -c` against LMS libs, XML, strings) | `scripts/check.sh` |
| Boot LMS with the plugin and `t/music`, scan, run `t/smoke.sh` | `scripts/smoke-test.sh` |
| Run LMS from source with the plugin (foreground) | `scripts/dev-server.sh` |
| Same in background / stop / status | `scripts/dev-server.sh start` / `stop` / `status` |
| Send a CLI command to the dev server | `scripts/lms.sh albums 0 10 tags:la` |
| Release | GitHub Actions, "Release" workflow, enter a version |

Run `scripts/check.sh` after every change and `scripts/smoke-test.sh` before you finish.
Both need only `perl`, `git` and `curl`: LMS bundles its CPAN modules, so there is nothing to
install. The dev server stores state in `.lms/state` (logs in `.lms/state/logs/`), music in
`.lms/music`, and listens on port 9000 (`LMS_HTTP` to change). If LMS is already running on
the machine, set `LMS_HTTP=9100 LMS_CLI=9190`. When running as root it switches to the
`nobody` user, because LMS refuses to run as root.

**Verifying behaviour:** use `scripts/lms.sh` (JSON-RPC) rather than the web UI. Most UI menus
can be reached as CLI queries. For example, an album's context menu is
`scripts/lms.sh albuminfo items 0 50 album_id:<id>`, and following an item uses the
`item_id:` the previous result returned. The CLI reference is served by the dev server at
`/html/docs/cli-api.html`.

## Two processes: server and scanner

- **Server** (`slimserver.pl`) loads `<module>` (`Plugin.pm`) and calls `initPlugin` and,
  later, `postinitPlugin`. It has players, the web UI, the CLI and an event loop.
- **Scanner** (`scanner.pl`) is a separate process launched for library scans. It loads
  `<importmodule>` (`Importer.pm`) **only**, and calls its `initPlugin`. `main::SCANNER` is true there.
  There are no players, no web UI and no timers. Prefs are shared through the YAML pref files.
- Code shared by both goes in a separate module (e.g. `Plugins::<Name>::Common`) that does not
  `use` server-only modules (`Slim::Web::*`, `Slim::Player::*`, `Slim::Buttons::*`).
- Post-scan hook: `Slim::Music::Import->addImporter($class, { type => 'post', weight => N,
  onlineLibraryOnly => 1, use => 1 })`. Then `startScan` runs after every scan. It must call
  `Slim::Music::Import->endImporter($class)`. Weight orders importers: VirtualLibraries
  is 100 and OnlineLibrary's genre mapping is 100. `onlineLibraryOnly => 1` means it also runs on
  scans that only refresh online libraries (Spotty, Qobuz, Tidal "add to library").

## Conventions

- Tabs for indentation in Perl, XML, HTML and strings.txt. `use strict;` in every module, and end modules with `1;`.
- Logging: `my $log = Slim::Utils::Log->addLogCategory({ category => 'plugin.<lcname>', ... })`
  once, in Plugin.pm. Other modules use `logger('plugin.<lcname>')`. Guard every debug or info call:
  `main::INFOLOG && $log->is_info && $log->info(...)` (and `main::DEBUGLOG && $log->is_debug`).
  These constants are compiled out in production builds. Turn debug on with
  `LMS_ARGS="--debug plugin.<lcname>=debug" scripts/dev-server.sh`.
- Prefs: `my $prefs = preferences('plugin.<lcname>'); $prefs->init({ key => default });`.
  They're stored in `<prefsdir>/plugin/<lcname>.prefs`. Values can be refs (arrays and hashes). Call
  `$prefs->set(key => $value)` again after mutating a ref, otherwise the change won't be saved.
- Strings: every user-visible string is a token in `strings.txt`, and plugin tokens start with
  `PLUGIN_<UCNAME>_`. Use `cstring($client, 'TOKEN', @args)` in code and `[% "TOKEN" | string %]`
  in templates. `%s` placeholders are filled by sprintf.
- Never block the server: no `sleep`, no synchronous HTTP (`LWP` etc.) in server code. Use
  `Slim::Networking::SimpleAsyncHTTP` and `Slim::Utils::Timers`. Blocking is fine in the scanner.
- Database: `Slim::Schema->dbh` gives a DBI handle to the SQLite library DB, and
  `Slim::Schema->rs('Album')->find($id)` gives DBIx::Class objects. The schema is in `SQL/SQLite/schema_*_up.sql`.
  After writing directly, call `Slim::Schema->wipeCaches` in the server and
  `Slim::Schema->forceCommit` in the scanner.
- **Row IDs are not stable.** A "clear library and rescan" recreates every album, track and contributor
  with new IDs. Anything you persist must use stable keys: names, MusicBrainz IDs, `extid`
  (online sources, e.g. `spotify:album:…`), or file URLs.
- Compatibility: `install.xml` `minVersion` is the oldest LMS you support. Check that
  any API you use exists in that version (`git log -S` in the slimserver repo).

## Strings

```
PLUGIN_MYPLUGIN_HELLO
	EN	Hello %s
	DE	Hallo %s
```

The token goes on its own line, then one line per language: TAB, language code, TAB, text.
Spaces instead of tabs break loading silently, and `scripts/check.sh` catches that.

## Releasing

1. Merge to `main` with CI green.
2. Actions → **Release** → Run workflow → version (e.g. `1.2.0`).
3. The workflow bumps `plugin/install.xml`, builds `<Name>-<version>.zip`, updates
   `repo.xml` (version, url, sha1), commits, tags and creates a GitHub release.
4. Users add `https://raw.githubusercontent.com/<owner>/<repo>/main/repo.xml` under
   *Settings → Manage Plugins → Additional Repositories*. To be listed in the official
   repository, open a PR adding that URL to
   <https://github.com/LMS-Community/lms-plugin-repository>.

## Gotchas

- A plugin that fails to compile is disabled with an error in `server.log`, and the UI doesn't show
  it. Always check the log (`grep -i plugins::<name> .lms/state/logs/server.log`).
- Scans that run inside the server (auto-rescan on file changes, "Rescan Album",
  `rescan album <id>`) do **not** run post-scan importers. They only send `rescan done`. If
  your importer has to keep the library in some state, also subscribe to
  `[['rescan'], ['done']]` in `Plugin.pm` and keep the work idempotent.
- `$prefs->set` writes the file about 10 seconds later. The scanner is a separate process
  that reads the pref files, so call `$prefs->savenow` when a scan might start straight away
  and must see the change. Never write prefs from the scanner: the server would overwrite it.
- Material (and other clients) cache browse lists keyed on the server's last scan time
  (`serverstatus` → `lastscan`). After changing the library outside a scan, bump
  `metainformation.lastRescanTime` or they keep showing stale lists. `Plugin::_libraryChanged`
  does this.
- Don't use `showBriefly` on result items of info-menu actions: in Material (jive / `menu:1`
  requests) LMS sends those to the player's display and drops them from the reply, so the
  app shows nothing. Return a plain `type => 'text'` item. To test the way Material does,
  follow `item_loop[].actions.go` with `menu:1` on one keep-alive connection: LMS caches
  info menus per connection (see `jive_go` in `t/smoke.pl`).
- Material pushes `serverstatus` (and so notices a new `lastscan`) on any `rescan ...`
  notification, otherwise once a minute. `_libraryChanged` sends `rescan libraryoverrides`.
- After a `search` item, LMS puts the term into the result items' ids (`7.2_lennon.0`).
  Follow those ids without sending `search:` again, or the term is appended twice.
- `genreinfo` (unlike `artistinfo`/`albuminfo`) keeps no per-connection copy of the menu,
  and apps follow submenus without `genre_id`, so any genre submenu fails with "Bad params"
  in Material. `genreInfoMenu` sends apps to our own `libraryoverrides items` query (an item
  `jive` go action), which keeps that copy.
- Track composers come back from `titles`/`songinfo` with `tags:A` (as `composer`), not `tags:c`.
- Info-menu item ids (`item_id:` in `albuminfo items`) are positions. They change when the
  menu's contents change, so look items up by name in tests.
- In Perl test helpers like `ok($cond, $desc)`, a failed `=~` in list context returns `()`
  and shifts `$desc` into `$cond`, which makes the check pass. Give the helper a `($$)`
  prototype or wrap conditions in `scalar(...)`.
- `initPlugin` in `Plugin.pm` should call `$class->SUPER::initPlugin(@_)` (Slim::Plugin::Base).
- Template files are cached by the server. Restart the dev server after editing HTML.
- `install.xml` `<id>` must stay the same forever: LMS uses it to track the installation.
- Album/Track/Artist info menus (`Slim::Menu::*Info->registerInfoProvider`) are what Material
  skin shows under "More". They're the easiest place to add actions to library items.
- LMS core maintainers have said they won't accept AI-generated PRs to LMS itself. This
  template is for third-party plugins, so say in your README if AI helped write yours.
