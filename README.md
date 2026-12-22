# Library Overrides for Lyrion Music Server

Override how artists, albums, composers and genres appear in your Lyrion library without
touching your tags.
Overrides work for local files and for Spotify (Spotty) and other online sources, and
they survive every rescan.

## Why overrides

Lyrion builds your library from tags, and some of what it shows can't be fixed by
editing them:

- **Artist names.** When files carry MusicBrainz artist IDs, Lyrion names the artist after
  the *first* file it scanned with that ID. Different spellings in your other files'
  (album) artist tags are ignored.
- **Sort order.** Lyrion keeps one sort name per artist, taken from whichever of their
  tracks it happened to scan with a sort tag. One odd ARTISTSORT/ALBUMARTISTSORT tag among
  hundreds of tracks decides where the artist is filed.
- **Online services.** You can't edit the tags of albums from Spotify and other services
  in your library.
- **Composers and genres.** Online albums come with whatever composer and genre the
  service gives them, often none. Near-duplicates such as "Hip-Hop" and "Hip Hop" split one
  genre in two.

The usual result is clutter: "Beatles" and "The Beatles", "DAFT PUNK" from Spotify next to
"Daft Punk" from your files, an artist filed under the wrong letter.

## Overrides

Each override is stored by the plugin and applied to the library after every scan,
including *Clear library and rescan everything* and online-library refreshes. Your files
are never changed. Overrides come at three levels: album, artist or genre, and
library-wide.

### Album: album artist, composer, genre

Open an album's menu (in Material: **⋮ / More**) → **Library overrides…**:

- **Album artist → *Artist***: suggestions are artists whose names differ only by case,
  accents, punctuation, "The" or "&"/"and".
- **Album artist → … (search for an artist)**.

The album and its tracks' artist and album artist entries now point to the new artist.
Other credits stay as they are: guest track artists, composers, conductors and bands.
**Remove override: album artist (back to …)** puts it back.

The same menu sets **composers** and the album's **genre**.

Composers follow *works* (Lyrion 9's classical works, from WORK tags). For each work on the
album there's a **Composer of "*Work*" (*composer*)…** submenu. A work override applies on
**every album with that work**, including albums added later. The same piece tagged
"Beethoven" on one album and "Ludwig van Beethoven" on another then becomes one work under
one composer. Other works on the album keep their composers.

Tracks that aren't part of a work (most pop albums, Spotify albums, or Lyrion before 9) get
an album composer override instead: every such track of the album gets exactly that
composer. On an album that has works too, these items are under
**Composer of the other tracks…**.

- **Composer → *Name***: suggestions are near-duplicates of the current composer.
- **Composer → … (search or type a name)**: pick anyone credited in your library, or
  **New composer "…"** for a name that isn't there yet.

Genre replaces what every track of the album has:

- **Genre → *Genre***: suggestions are near-duplicates of the album's current genres
  ("Rock & Roll" / "Rock and Roll").
- **Genre → … (search or type a genre)**: pick an existing genre, or **New genre "…"**.

**Remove override: composer / genre (back to …)** puts back what each track had. Removing
a work override separates the work again; albums added since the override come back after
a full rescan.

### Artist: rename or merge

Open an artist's menu → **Library overrides…**:

- **Rename (type the new name)**: for Spotify artists, or to keep your files' tags as they
  are. If another artist already has that name, you're offered a merge instead.
- **Merge into *Artist*** or **Merge into … (search for an artist)**: every credit of
  this artist moves to the other one. That includes album artist, track artist on other
  artists' albums and composer. The old artist disappears.

Artist overrides also apply to albums the old name gets later, such as a new Spotify album
or newly ripped files. To remove one, open the menu of the artist it now points to and choose
**Remove override: …**. Removing a merge puts back what the artist had when you merged.
Albums it got since come back after a full rescan.

Composers are artists too: open a composer's menu to rename them or merge them into
another artist, and every credit follows.

### Genre: rename or merge

Open a genre's menu → **Library overrides…**:

- **Rename (type the new name)**. If another genre already has that name (case doesn't
  matter, as in Lyrion), you're offered a merge instead.
- **Merge into *Genre*** or **Merge into … (search for a genre)**: every track of this
  genre moves to the other one, and the old genre disappears.

Like artist overrides, genre overrides also apply to tracks that get the old genre later.
To remove one, open the menu of the genre it now points to and choose
**Remove override: …**.

### Library-wide: ignore artist sort tags

In the plugin's settings, **Ignore artist sort tags** sorts every artist by the name you see.
"David Hillyard" then sorts under D, even if one of his tracks says "Hillyard, David".
"The" etc. are still skipped, as set in *Settings → Advanced → Ignored Articles*. To go back
to the tags, untick it and run *Clear library and rescan everything*.

### Settings page

*Settings → Manage Plugins → Library Overrides → Settings* lists every album, work, artist and
genre override, with **Remove** checkboxes. It also has the library-wide setting and a
**Re-apply all overrides** option.

## Install

Add this repository URL in *Settings → Manage Plugins → Additional Repositories*,
then install **Library Overrides**:

```
https://raw.githubusercontent.com/longshadowdev/lyrion-library-overrides/main/repo.xml
```

Requires LMS 8.3 or later.

## How it works

- Album overrides are keyed by something that stays the same across rescans. For online
  albums that's the service's album id (e.g. `spotify:album:…`). For tagged albums it's
  the MusicBrainz album id. Otherwise it's the album title plus the folder it's in.
- Artists and genres are stored by name, because LMS renumbers everything on a full rescan. A scan
  recreates an overridden artist's old name whenever a file or online track still credits
  it. The override then applies again, which is how later albums follow.
- A post-scan step in the scanner applies every override before library views are
  rebuilt. The server also applies them after scans that run inside it (auto-rescan,
  "Rescan Album").
- Removing an override puts back what was there before, from a snapshot taken when it
  was added.

## Limitations

- Online albums are only affected once they're **in the library** (the service's
  "add to library" / Online Music Library integration). Spotty's own browse menus come
  straight from Spotify and can't be changed.
- Lyrion only creates works for tracks with a WORK tag, by default only in your classical
  genres (*Settings → My Music*). Tracks without one use the album composer override.
- Lyrion's Online Music Library genre mappings run after the scanner's re-apply step and
  can add genres to an online album. The server re-applies overrides once the scan is done,
  which removes them again.
- If you move or rename a local album's folder and it has no MusicBrainz id, its album
  override no longer matches. Add it again.
- LMS lists an online artist (one with a Spotify/Qobuz… id) even when it has no albums
  in the library. When every album of such an artist gets another album artist, the plugin
  clears that id so the empty artist disappears. Removing the override puts it back.
- Removing an override restores the tags as they were when it was added. If you edited
  the album's tags since then, run a rescan afterwards.
- After a change, Material can take a few seconds to show it. If a list looks stale,
  reopen it.

## Development

Built from [lyrion-plugin-template](https://github.com/longshadowdev/lyrion-plugin-template).
See [AGENTS.md](AGENTS.md). In short:

```bash
scripts/check.sh        # perl -c against LMS, XML, strings
scripts/smoke-test.sh   # boots LMS with t/music, runs the end-to-end checks in t/smoke.pl
scripts/dev-server.sh   # LMS from source with the plugin, http://localhost:9000
```

Written with help from an AI coding assistant (Claude Code).

## License

GPL-2.0
