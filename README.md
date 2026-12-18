# Merge Artists for Lyrion Music Server

Move a release to a different album artist, rename an artist, or merge two spellings
of the same artist into one: "Beatles" and "The Beatles", "AC/DC" and "ACDC", or
"DAFT PUNK" from Spotify and "Daft Punk" from your files.

- Works for **local files and online libraries** (Spotty/Spotify, Qobuz, Tidal, Deezer…
  albums added to the LMS library). It doesn't edit tags, so it works where you can't.
- Moves are stored as **overrides** and re-applied after every scan, including
  "Clear library and rescan everything" and online-library refreshes.
- **Rename an artist** or **move all of an artist's albums** to another artist, including
  albums added later.
- **Undo** at any time, from the album's or artist's menu, or the settings page.
- Optional: **ignore artist sort tags**, so artists sort by the name you see.

## Use

1. Open an album's menu (in Material: the album's **⋮ / More** menu) and choose
   **Move to another artist…**
2. Pick a suggestion (artists whose names differ only by case, accents, punctuation,
   "The" or "&"/"and"), or **Search for an artist**.
3. Confirm **Move "Album" to Artist**.

The album, its tracks' artist and album artist entries now point to the new artist.
The old artist disappears from browsing once none of its albums are left. Other
contributors are left alone: guest track artists, composers, conductors and bands.

To undo, open the album's menu again and choose **Undo move (back to …)**. Or open
the plugin's settings (*Settings → Manage Plugins → Merge Artists → Settings*), which
list every moved album: tick **Undo** and save.

### Rename an artist, or move all their albums

Open an artist's menu (in Material: the artist's **⋮ / More** menu) and choose
**Rename or merge artist…**:

- **Rename artist**: type the new name and confirm. Handy for Spotify and other online
  artists whose tags you can't edit, or to keep your files' tags as they are. If another
  artist already has that name, you're offered to merge into it instead.
- **Move all albums to …**: pick a suggested artist or search for one, and confirm.

Both are stored as rules and re-applied after every scan, so albums the old name gets
later (a new Spotify album, newly ripped files) follow too. Unlike moving a single album,
a merge moves *every* credit of the artist: album artist, track artist on other artists'
albums, composer and so on. The old artist disappears.

To undo, open the menu of the artist it was renamed or merged into and choose
**Undo rename** / **Undo merge**, or use the plugin's settings. Undoing a merge puts back
what the artist had when you merged it. Albums it got later return after
*Clear library and rescan everything*.

### Ignore artist sort tags

LMS sorts artists by their ALBUMARTISTSORT/ARTISTSORT tags when files have them, so
"David Hillyard" tagged "Hillyard, David" is filed under H. Tick **Ignore artist sort
tags** in the plugin's settings to sort every artist by their shown name instead. Leading
words such as "The" are still skipped, as set in *Settings → Advanced → Ignored Articles*.
The setting is re-applied after every scan. To go back to the tags, untick it and run
*Clear library and rescan everything*.

## Install

Add this repository URL in *Settings → Manage Plugins → Additional Repositories*,
then install **Merge Artists**:

```
https://raw.githubusercontent.com/longshadowdev/lyrion-merge-artists/main/repo.xml
```

Requires LMS 8.3 or later.

## How it works

- Each move is stored in the plugin's prefs, keyed by something that stays the same
  across rescans. For online albums that's the service's album id (e.g. `spotify:album:…`).
  For tagged albums it's the MusicBrainz album id. Otherwise it's the album title plus
  the folder it's in.
- The target artist is stored by name (and MusicBrainz id), because LMS renumbers
  everything on a full rescan.
- A post-scan step in the scanner re-applies every override before library views are
  rebuilt. The server also re-applies after scans that run inside it (auto-rescan,
  "Rescan Album").
- Undo puts back exactly what was there before the move, from a snapshot taken at
  move time.

## Limitations

- Online albums are only affected once they're **in the library** (the service's
  "add to library" / Online Music Library integration). Spotty's own browse menus come
  straight from Spotify and can't be changed.
- Moves are per release. To merge a whole artist, move each of their albums. With the
  suggestions this is usually two taps per album.
- If you move a local album to another folder or rename it, and it has no MusicBrainz
  id, the override no longer matches. Move it again.
- LMS lists an online artist (one with a Spotify/Qobuz… id) even when it has no albums
  in the library. When you move all of an artist's albums away, the plugin clears that id
  so the empty artist disappears, and undo puts it back. Opening the artist from a
  Spotify menu (e.g. a track's "Artist") still works.
- Undo restores the tags as they were at move time. If you edited the album's tags
  since then, run a rescan after undoing.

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
