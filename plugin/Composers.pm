package Plugins::LibraryOverrides::Composers;

# Album composer overrides: give every track of an album that isn't part of a
# work exactly one composer. Tracks in a work follow work overrides instead
# (Works.pm), so an album with several works by different composers isn't
# flattened. Used by the server and the scanner, like Apply.pm.
#
# A composer override is stored by album key (prefs "composerOverrides"):
#   {
#     title     => album title (used to find local albums again)
#     toName    => composer name
#     toMbid    => composer MusicBrainz id, if any
#     fromNames => [ composers those tracks had before ]
#     undo      => snapshot() taken before the first change
#     created   => epoch seconds
#   }
#
# What it changes, role COMPOSER (2):
#   contributor_track   the album's tracks outside works: exactly the new composer
#   contributor_album   the album: the composers of its tracks (syncAlbums)
#   library_contributor the new composer added to libraries holding the album

use strict;

use Slim::Schema;
use Slim::Utils::Log;

use Plugins::LibraryOverrides::Apply;
use Plugins::LibraryOverrides::Works;

my $log = logger('plugin.libraryoverrides');

sub dbh { Slim::Schema->dbh }

sub _noWork { Plugins::LibraryOverrides::Works->noWorkSql(shift) }

# Number of the album's tracks that aren't part of a work.
sub trackCount {
	my ($class, $albumId) = @_;
	my ($n) = dbh->selectrow_array('SELECT COUNT(*) FROM tracks t WHERE t.album = ?' . _noWork('t'), undef, $albumId);
	return $n || 0;
}

# Composer ids of the album's tracks outside works.
sub ids {
	my ($class, $albumId) = @_;

	return sort { $a <=> $b } @{ dbh->selectcol_arrayref(
		'SELECT DISTINCT ct.contributor FROM contributor_track ct JOIN tracks t ON t.id = ct.track
		 WHERE t.album = ? AND ct.role = 2' . _noWork('t'), undef, $albumId
	) };
}

sub names {
	my ($class, $albumId) = @_;

	my %seen;
	return sort { lc($a) cmp lc($b) } grep { defined && !$seen{$_}++ }
		map { Plugins::LibraryOverrides::Apply->contributorName($_) } $class->ids($albumId);
}

# Is every track outside works credited with exactly composer $toId?
sub isExactly {
	my ($class, $albumId, $toId) = @_;

	my ($other) = dbh->selectrow_array(
		'SELECT COUNT(*) FROM contributor_track ct JOIN tracks t ON t.id = ct.track
		 WHERE t.album = ? AND ct.role = 2 AND ct.contributor != ?' . _noWork('t'), undef, $albumId, $toId
	);
	my ($missing) = dbh->selectrow_array(
		'SELECT COUNT(*) FROM tracks t WHERE t.album = ?' . _noWork('t') . ' AND NOT EXISTS
		 (SELECT 1 FROM contributor_track ct WHERE ct.track = t.id AND ct.role = 2 AND ct.contributor = ?)', undef, $albumId, $toId
	);

	return !$other && !$missing;
}

# Make the album's composer rows (contributor_album, role 2) match its tracks'.
sub syncAlbums {
	my ($class, @albumIds) = @_;
	my $dbh = dbh;

	for my $albumId (@albumIds) {
		$dbh->do(
			'DELETE FROM contributor_album WHERE album = ? AND role = 2 AND contributor NOT IN
			 (SELECT ct.contributor FROM contributor_track ct JOIN tracks t ON t.id = ct.track WHERE t.album = ? AND ct.role = 2)',
			undef, $albumId, $albumId
		);
		$dbh->do(
			'INSERT OR IGNORE INTO contributor_album (role, contributor, album)
			 SELECT DISTINCT 2, ct.contributor, t.album FROM contributor_track ct JOIN tracks t ON t.id = ct.track
			 WHERE t.album = ? AND ct.role = 2', undef, $albumId
		);
		$dbh->do(
			'INSERT OR IGNORE INTO library_contributor (library, contributor)
			 SELECT DISTINCT la.library, ca.contributor FROM library_album la
			 JOIN contributor_album ca ON ca.album = la.album WHERE la.album = ? AND ca.role = 2', undef, $albumId
		);
	}
}

# Make $toId the only composer of every track outside works.
# Idempotent: returns 0 when there's nothing to change, else 1.
sub apply {
	my ($class, $albumId, $toId) = @_;

	return 0 if !$class->trackCount($albumId) || $class->isExactly($albumId, $toId);

	my @old = grep { $_ != $toId } $class->ids($albumId);
	my $dbh = dbh;

	$dbh->do('DELETE FROM contributor_track WHERE role = 2 AND track IN (SELECT t.id FROM tracks t WHERE t.album = ?' . _noWork('t') . ')',
		undef, $albumId);
	$dbh->do('INSERT OR IGNORE INTO contributor_track (role, contributor, track) SELECT 2, ?, t.id FROM tracks t WHERE t.album = ?' . _noWork('t'),
		undef, $toId, $albumId);

	$class->syncAlbums($albumId);
	Plugins::LibraryOverrides::Apply->hideIfEmpty(@old);

	main::INFOLOG && $log->is_info && $log->info("Set composer of album $albumId to contributor $toId (was: @old)");

	return 1;
}

# The composer credits of the album's tracks outside works, by name and track
# URL (row ids change on a rescan).
sub snapshot {
	my ($class, $albumId) = @_;

	return {
		tracks => dbh->selectall_arrayref(
			'SELECT t.url, c.name, c.musicbrainz_id FROM contributor_track ct
			 JOIN tracks t ON t.id = ct.track JOIN contributors c ON c.id = ct.contributor
			 WHERE t.album = ? AND ct.role = 2' . _noWork('t') . ' ORDER BY t.id, c.id', undef, $albumId
		),
	};
}

# Put back the composer credits captured by snapshot(), on tracks outside works.
sub restore {
	my ($class, $albumId, $snap) = @_;
	return 0 unless $snap && ref $snap eq 'HASH';

	my $apply = 'Plugins::LibraryOverrides::Apply';
	my $dbh   = dbh;
	my @was   = $class->ids($albumId);

	my %cid;
	my $cid = sub {
		my ($name, $mbid) = @_;
		$cid{$name . "\0" . ($mbid // '')} //= $apply->contributorId($name, $mbid, 1);
	};

	my %trackIds = map { $_->[1] => $_->[0] } @{ $dbh->selectall_arrayref(
		'SELECT t.id, t.url FROM tracks t WHERE t.album = ?' . _noWork('t'), undef, $albumId
	) };

	$dbh->do('DELETE FROM contributor_track WHERE role = 2 AND track = ?', undef, $_) for values %trackIds;

	for my $row (@{ $snap->{tracks} || [] }) {
		my ($url, $name, $mbid) = @$row;
		my $track = $trackIds{$url} or next;
		$dbh->do('INSERT OR IGNORE INTO contributor_track (role, contributor, track) VALUES (2, ?, ?)', undef, $cid->($name, $mbid), $track);
	}

	$class->syncAlbums($albumId);

	my %now = map { $_ => 1 } $class->ids($albumId);
	$apply->hideIfEmpty(grep { !$now{$_} } @was);

	main::INFOLOG && $log->is_info && $log->info("Restored composers of album $albumId");

	return 1;
}

1;
