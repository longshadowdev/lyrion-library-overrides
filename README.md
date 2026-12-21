# Library Overrides for Lyrion Music Server

Override how artists and albums appear in your Lyrion library without touching your tags.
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

The usual result is clutter: "Beatles" and "The Beatles", "DAFT PUNK" from Spotify next to
"Daft Punk" from your files, an artist filed under the wrong letter.

## Overrides

Each override is stored by the plugin and applied to the library after every scan,
including *Clear library and rescan everything* and online-library refreshes. Your files
are never changed. Overrides come in three levels.

### Album: album artist

Open an album's menu (in Material: **⋮ / More**) → **Library overrides…**:

- **Album artist → *Artist***: suggestions are artists whose names differ only by case,
  accents, punctuation, "The" or "&"/"and".
- **Album artist → … (search for an artist)**.

The album and its tracks' artist and album artist entries now point to the new artist.
Other credits stay as they are: guest track artists, composers, conductors and bands.
**Remove override: album artist (back to …)** puts it back.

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

### Library-wide: ignore artist sort tags

In the plugin's settings, **Ignore artist sort tags** sorts every artist by the name you see.
"David Hillyard" then sorts under D, even if one of his tracks says "Hillyard, David".
"The" etc. are still skipped, as set in *Settings → Advanced → Ignored Articles*. To go back
to the tags, untick it and run *Clear library and rescan everything*.

### Settings page

*Settings → Manage Plugins → Library Overrides → Settings* lists every album and artist
override, with **Remove** checkboxes. It also has the library-wide setting and a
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
- Artists are stored by name, because LMS renumbers everything on a full rescan. A scan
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
