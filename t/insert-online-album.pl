#!/usr/bin/env perl
# Test fixture: insert an album the way Spotty's importer stores it (see
# Spotty Importer.pm _prepareTrack): remote tracks, albums.extid set, the album
# artist as ARTIST (role 1) and TRACKARTIST (role 6) on every track and on the
# album, and no ALBUMARTIST (role 5).
#
#   perl -I scripts/lib -MLMSCheckEnv t/insert-online-album.pl [--refresh] <library.db> <extid> <album> <artist> [<track>...]
#
# Run from the LMS checkout directory (or set LMS_DIR). Re-running with the same
# extid resets the album to the given artist, like a fresh online import would.
# --refresh re-adds the artist's rows but leaves albums.contributor alone, like
# a Spotty library refresh of an album that already exists.
use strict;
use DBI;
use Slim::Utils::Text;

my $refresh = @ARGV && $ARGV[0] eq '--refresh' ? shift @ARGV : 0;
my ($db, $extid, $album, $artist, @tracks) = @ARGV;
die "usage: $0 <library.db> <extid> <album> <artist> [<track>...]\n" unless $artist;
@tracks = ('Track 1', 'Track 2') unless @tracks;

my $dbh = DBI->connect("dbi:SQLite:dbname=$db", '', '', { RaiseError => 1, AutoCommit => 1, sqlite_unicode => 1 });
$dbh->sqlite_busy_timeout(10_000);

# Spotty passes ARTIST_EXTID, so the artist gets a spotify:artist: extid. LMS
# lists artists with an extid even when they have no albums ("online-only").
(my $artistExtid = 'spotify:artist:' . lc $artist) =~ s/\W+/-/g;
my ($cid) = $dbh->selectrow_array('SELECT id FROM contributors WHERE name = ?', undef, $artist);
if (!$cid) {
	$dbh->do('INSERT INTO contributors (name, namesort, namesearch, extid) VALUES (?, ?, ?, ?)', undef,
		$artist, Slim::Utils::Text::ignoreCaseArticles($artist), Slim::Utils::Text::ignoreCase($artist, 1), $artistExtid);
	$cid = $dbh->last_insert_id(undef, undef, undef, undef);
}
else {
	$dbh->do('UPDATE contributors SET extid = ? WHERE id = ?', undef, $artistExtid, $cid);
}

my ($aid) = $dbh->selectrow_array('SELECT id FROM albums WHERE extid = ?', undef, $extid);
if ($aid && !$refresh) {
	$dbh->do('DELETE FROM contributor_album WHERE album = ?', undef, $aid);
	$dbh->do('DELETE FROM contributor_track WHERE track IN (SELECT id FROM tracks WHERE album = ?)', undef, $aid);
	$dbh->do('UPDATE albums SET contributor = ?, compilation = 0 WHERE id = ?', undef, $cid, $aid);
}
elsif ($aid) {
	# LMS rewrites contributor_track per track and REPLACEs contributor_album rows
	$dbh->do('DELETE FROM contributor_track WHERE track IN (SELECT id FROM tracks WHERE album = ?)', undef, $aid);
}
else {
	$dbh->do('INSERT INTO albums (title, titlesort, titlesearch, contributor, extid, compilation) VALUES (?, ?, ?, ?, ?, 0)', undef,
		$album, Slim::Utils::Text::ignoreCaseArticles($album), Slim::Utils::Text::ignoreCase($album, 1), $cid, $extid);
	$aid = $dbh->last_insert_id(undef, undef, undef, undef);
}

my $n = 0;
for my $title (@tracks) {
	$n++;
	(my $tid = "$extid:$n") =~ s/:album:/:track:/;
	my $url = "spotify://$tid";
	my ($trackId) = $dbh->selectrow_array('SELECT id FROM tracks WHERE url = ?', undef, $url);
	if (!$trackId) {
		$dbh->do('INSERT INTO tracks (url, title, titlesort, titlesearch, album, tracknum, remote, audio, content_type, extid, primary_artist, secs)
			VALUES (?, ?, ?, ?, ?, ?, 1, 1, ?, ?, ?, 60)', undef,
			$url, $title, uc $title, Slim::Utils::Text::ignoreCase($title, 1), $aid, $n, 'spt', $tid, $cid);
		$trackId = $dbh->last_insert_id(undef, undef, undef, undef);
	}
	else {
		$dbh->do('UPDATE tracks SET primary_artist = ? WHERE id = ?', undef, $cid, $trackId);
	}
	for my $role (1, 6) {
		$dbh->do('INSERT OR IGNORE INTO contributor_track (role, contributor, track) VALUES (?, ?, ?)', undef, $role, $cid, $trackId);
		$dbh->do('INSERT OR IGNORE INTO contributor_album (role, contributor, album) VALUES (?, ?, ?)', undef, $role, $cid, $aid);
	}
}

print "$aid\n" if -t STDOUT;
