package Plugins::LibraryOverrides::Composers;

# Composer overrides: give every track of an album exactly one composer.
# Used by the server and the scanner, like Apply.pm.
#
# A composer override is stored by album key (prefs "composerOverrides"):
#   {
#     title     => album title (used to find local albums again)
#     toName    => composer name
#     toMbid    => composer MusicBrainz id, if any
#     fromNames => [ composers the album had before ]
#     undo      => snapshot() taken before the first change
#     created   => epoch seconds
#   }
#
# What it changes, for that album only, role COMPOSER (2):
#   contributor_track   every track: exactly the new composer
#   contributor_album   the album: exactly the new composer
#   library_contributor the new composer added to libraries holding the album
# Works (works.composer, LMS 9) are left alone.

use strict;

use Slim::Schema;
use Slim::Utils::Log;

use Plugins::LibraryOverrides::Apply;

use constant COMPOSER => 2;

my $log = logger('plugin.libraryoverrides');

sub dbh { Slim::Schema->dbh }

# Contributor ids credited as composer on the album or its tracks.
sub ids {
	my ($class, $albumId) = @_;

	return sort { $a <=> $b } @{ dbh->selectcol_arrayref(
		'SELECT contributor FROM contributor_album WHERE album = ? AND role = 2
		 UNION SELECT ct.contributor FROM contributor_track ct JOIN tracks t ON t.id = ct.track
		 WHERE t.album = ? AND ct.role = 2', undef, $albumId, $albumId
	) };
}

sub names {
	my ($class, $albumId) = @_;

	my %seen;
	return sort { lc($a) cmp lc($b) } grep { defined && !$seen{$_}++ }
		map { Plugins::LibraryOverrides::Apply->contributorName($_) } $class->ids($albumId);
}

# Is every track's (and the album's) only composer $toId?
sub isExactly {
	my ($class, $albumId, $toId) = @_;

	my ($other) = dbh->selectrow_array(
		'SELECT COUNT(*) FROM contributor_track ct JOIN tracks t ON t.id = ct.track
		 WHERE t.album = ? AND ct.role = 2 AND ct.contributor != ?', undef, $albumId, $toId
	);
	my ($missing) = dbh->selectrow_array(
		'SELECT COUNT(*) FROM tracks t WHERE t.album = ? AND NOT EXISTS
		 (SELECT 1 FROM contributor_track ct WHERE ct.track = t.id AND ct.role = 2 AND ct.contributor = ?)', undef, $albumId, $toId
	);
	my ($albumOther) = dbh->selectrow_array(
		'SELECT COUNT(*) FROM contributor_album WHERE album = ? AND role = 2 AND contributor != ?', undef, $albumId, $toId
	);
	my ($albumHas) = dbh->selectrow_array(
		'SELECT COUNT(*) FROM contributor_album WHERE album = ? AND role = 2 AND contributor = ?', undef, $albumId, $toId
	);

	return !$other && !$missing && !$albumOther && $albumHas;
}

# Make $toId the only composer of the album and every one of its tracks.
# Idempotent: returns 0 when there's nothing to change, else 1.
sub apply {
	my ($class, $albumId, $toId) = @_;

	return 0 if $class->isExactly($albumId, $toId);

	my @old = grep { $_ != $toId } $class->ids($albumId);
	my $dbh = dbh;

	$dbh->do('DELETE FROM contributor_track WHERE role = 2 AND track IN (SELECT id FROM tracks WHERE album = ?)', undef, $albumId);
	$dbh->do('INSERT OR IGNORE INTO contributor_track (role, contributor, track) SELECT 2, ?, id FROM tracks WHERE album = ?',
		undef, $toId, $albumId);

	$dbh->do('DELETE FROM contributor_album WHERE role = 2 AND album = ?', undef, $albumId);
	$dbh->do('INSERT OR IGNORE INTO contributor_album (role, contributor, album) VALUES (2, ?, ?)', undef, $toId, $albumId);

	$dbh->do(
		'INSERT OR IGNORE INTO library_contributor (library, contributor)
		 SELECT DISTINCT library, ? FROM library_album WHERE album = ?', undef, $toId, $albumId
	);

	Plugins::LibraryOverrides::Apply->hideIfEmpty(@old);

	main::INFOLOG && $log->is_info && $log->info("Set composer of album $albumId to contributor $toId (was: @old)");

	return 1;
}

# The album's composer credits, by name and track URL (row ids change on a rescan).
sub snapshot {
	my ($class, $albumId) = @_;

	return {
		album  => dbh->selectall_arrayref(
			'SELECT c.name, c.musicbrainz_id FROM contributor_album ca JOIN contributors c ON c.id = ca.contributor
			 WHERE ca.album = ? AND ca.role = 2 ORDER BY c.id', undef, $albumId
		),
		tracks => dbh->selectall_arrayref(
			'SELECT t.url, c.name, c.musicbrainz_id FROM contributor_track ct
			 JOIN tracks t ON t.id = ct.track JOIN contributors c ON c.id = ct.contributor
			 WHERE t.album = ? AND ct.role = 2 ORDER BY t.id, c.id', undef, $albumId
		),
	};
}

# Put back the composer credits captured by snapshot().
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

	my %trackIds = map { $_->[1] => $_->[0] } @{ $dbh->selectall_arrayref('SELECT id, url FROM tracks WHERE album = ?', undef, $albumId) };

	$dbh->do('DELETE FROM contributor_track WHERE role = 2 AND track IN (SELECT id FROM tracks WHERE album = ?)', undef, $albumId);
	$dbh->do('DELETE FROM contributor_album WHERE role = 2 AND album = ?', undef, $albumId);

	for my $row (@{ $snap->{album} || [] }) {
		$dbh->do('INSERT OR IGNORE INTO contributor_album (role, contributor, album) VALUES (2, ?, ?)', undef, $cid->(@$row), $albumId);
	}
	for my $row (@{ $snap->{tracks} || [] }) {
		my ($url, $name, $mbid) = @$row;
		my $track = $trackIds{$url} or next;
		$dbh->do('INSERT OR IGNORE INTO contributor_track (role, contributor, track) VALUES (2, ?, ?)', undef, $cid->($name, $mbid), $track);
	}

	$dbh->do(
		'INSERT OR IGNORE INTO library_contributor (library, contributor)
		 SELECT DISTINCT la.library, ca.contributor FROM library_album la
		 JOIN contributor_album ca ON ca.album = la.album WHERE la.album = ? AND ca.role = 2', undef, $albumId
	);

	my %now = map { $_ => 1 } $class->ids($albumId);
	$apply->hideIfEmpty(grep { !$now{$_} } @was);

	main::INFOLOG && $log->is_info && $log->info("Restored composers of album $albumId");

	return 1;
}

1;
