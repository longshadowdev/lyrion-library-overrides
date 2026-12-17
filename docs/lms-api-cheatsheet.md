# LMS API cheatsheet

Paths are relative to the slimserver checkout (`scripts/lms-checkout.sh` prints it).
Built-in plugins in `Slim/Plugin/*` are the best worked examples.

## Plugin lifecycle

| Topic | Where | Notes |
| --- | --- | --- |
| Base class | `Slim/Plugin/Base.pm` | `initPlugin`, `postinitPlugin`, `shutdownPlugin`, `getDisplayName` |
| Loading / manifest fields | `Slim/Utils/PluginManager.pm` | `module` (server) vs `importmodule` (scanner) |
| OPML/menu-style plugin | `Slim/Plugin/OPMLBased.pm` | Adds a top-level menu with a `feed` callback. Example: `Slim/Plugin/Podcast/Plugin.pm` |
| Settings page | `Slim/Web/Settings.pm` | `name`, `page`, `prefs`, `handler`. Example: `Slim/Plugin/RadioArtwork/Settings.pm` |

## Menus and UI

| Topic | Where | Notes |
| --- | --- | --- |
| Album / Track / Artist "More" menus | `Slim/Menu/AlbumInfo.pm`, `TrackInfo.pm`, `ArtistInfo.pm`, `Base.pm` | `->registerInfoProvider(name => (after => 'top', func => \&cb))`. `cb($client, $url, $obj, $remoteMeta, $tags)` returns item(s) |
| Item format | `Slim/Control/XMLBrowser.pm` | `{ name, type => 'text'\|'link'\|'search'\|'redirect', url => \&cb, passthrough => [...], nextWindow => 'parent'\|'refresh'\|'home' }` |
| Squeezeplay / Material home menu | `Slim/Control/Jive.pm` | `registerPluginMenu(\@items, 'extras')` |
| Custom web page | `Slim/Web/Pages.pm` | `addPageFunction(qr/.../, \&handler)` |

## Commands, events, async

| Topic | Where | Notes |
| --- | --- | --- |
| Add a CLI/JSON-RPC command | `Slim/Control/Request.pm` | `addDispatch(['myplugin','cmd'], [needClient, isQuery, hasTags, \&fn])` |
| Subscribe to events | `Slim/Control/Request.pm` | `subscribe(\&cb, [['rescan'], ['done']])`, `notifyFromArray(undef, ['library','changed',1])` |
| Timers | `Slim/Utils/Timers.pm` | `Slim::Utils::Timers::setTimer($obj, time() + 5, \&cb)`, `killTimers` |
| Async HTTP | `Slim/Networking/SimpleAsyncHTTP.pm` | `->new(\&ok, \&err, {timeout => 15})->get($url)` |
| Cache | `Slim/Utils/Cache.pm` | `Slim::Utils::Cache->new()->set($k, $v, '1 day')` |
| CLI reference | `HTML/EN/html/docs/cli-api.html` | Also served at `http://localhost:9000/html/docs/cli-api.html` |

## Library database

| Topic | Where | Notes |
| --- | --- | --- |
| Schema | `SQL/SQLite/schema_1_up.sql` + later `schema_*_up.sql` | Tables: `tracks`, `albums`, `contributors`, `contributor_album`, `contributor_track`, `genres`, ... |
| Handles | `Slim/Schema.pm` | `Slim::Schema->dbh` (DBI), `->rs('Album')` (DBIx::Class), `wipeCaches`, `forceCommit` |
| Contributor roles | `Slim/Schema/Contributor.pm` | ARTIST=1, COMPOSER=2, CONDUCTOR=3, BAND=4, ALBUMARTIST=5, TRACKARTIST=6 |
| Scan pipeline / post-scan hooks | `Slim/Music/Import.pm` | `addImporter`, `type => 'post'`, `weight`, `onlineLibraryOnly`, `endImporter` |
| Example post-scan importer | `Slim/Plugin/OnlineLibrary/Importer.pm` | Runs on online-library rows after each scan |
| Online library sources | `Slim/Plugin/OnlineLibraryBase.pm` | Spotty/Qobuz/Tidal imports; rows have `extid` set |
| Progress bars | `Slim/Utils/Progress.pm` | Shown in Settings → Information during scans |
