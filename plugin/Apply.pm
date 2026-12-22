package Plugins::LibraryOverrides::Apply;

# Database operations for moving an album to another album artist.
# Used by the server (menu actions, re-apply after in-process rescans) and the
# scanner (post-scan importer). Only uses modules that are safe in both.
#
# What "moving an album from artist F to artist T" changes, for that album only:
#   contributor_album   roles ARTIST/ALBUMARTIST/TRACKARTIST: F -> T
#   contributor_track   same roles, for the album's tracks:   F -> T
#   albums.contributor  -> T (and compilation -> 0, so it shows under T)
#   tracks.primary_artist F -> T
#   library_contributor T added to every virtual library holding the album
# Composer, conductor, band and user-defined roles are left alone, as are
# track artists other than F (guests, features).

use strict;

use Digest::MD5 qw(md5_hex);

use Slim::Schema;
use Slim::Utils::Log;
use Slim::Utils::Text;

use Plugins::LibraryOverrides::Overrides;

use constant ROLES    => (1, 5, 6);    # ARTIST, ALBUMARTIST, TRACKARTIST
use constant ROLE_SQL => join(',', ROLES);

my $log = logger('plugin.libraryoverrides');

sub dbh { Slim::Schema->dbh }

# A key that identifies the album across "clear library and rescan", which
# gives every row a new id. Most stable first:
#   ext:<extid>    online library albums (spotify:album:..., qobuz:..., ...)
#   mbid:<id>      MusicBrainz album id from tags
#   local:<md5>    title + folder of the album's first track
sub albumKey {
	my ($class, $albumId) = @_;

	my ($title, $extid, $mbid) = dbh->selectrow_array(
		'SELECT title, extid, musicbrainz_id FROM albums WHERE id = ?', undef, $albumId
	);
	return unless defined $title;

	return ("ext:$extid", $title)  if $extid;
	return ("mbid:$mbid", $title)  if $mbid;
	return (_localKey($albumId, $title), $title);
}

sub _localKey {
	my ($albumId, $title) = @_;

	my ($url) = dbh->selectrow_array(
		'SELECT url FROM tracks WHERE album = ? ORDER BY disc, tracknum, id LIMIT 1', undef, $albumId
	);
	return unless $url;

	(my $dir = $url) =~ s{/[^/]*$}{};
	my $data = lc($title) . "\0" . $dir;
	utf8::encode($data) if utf8::is_utf8($data);

	return 'local:' . md5_hex($data);
}

# Album ids in the current database matching an override's key.
sub findAlbums {
	my ($class, $key, $title) = @_;

	if ($key =~ /^ext:(.+)$/) {
		return @{ dbh->selectcol_arrayref('SELECT id FROM albums WHERE extid = ?', undef, $1) };
	}
	if ($key =~ /^mbid:(.+)$/) {
		return @{ dbh->selectcol_arrayref('SELECT id FROM albums WHERE musicbrainz_id = ?', undef, $1) };
	}
	if ($key =~ /^local:/ && defined $title) {
		my $ids = dbh->selectcol_arrayref(
			'SELECT id FROM albums WHERE titlesearch = ?', undef, Slim::Utils::Text::ignoreCase($title, 1)
		);
		return grep { (_localKey($_, $title) || '') eq $key } @$ids;
	}

	return;
}

# The album's current album artist(s): ALBUMARTIST rows plus albums.contributor.
sub albumArtistIds {
	my ($class, $albumId) = @_;

	my %ids = map { $_ => 1 } @{ dbh->selectcol_arrayref(
		'SELECT contributor FROM contributor_album WHERE album = ? AND role = 5', undef, $albumId
	) };

	my ($main) = dbh->selectrow_array('SELECT contributor FROM albums WHERE id = ?', undef, $albumId);
	$ids{$main} = 1 if $main;

	return sort { $a <=> $b } keys %ids;
}

sub contributorName {
	my ($class, $id) = @_;
	my ($name) = dbh->selectrow_array('SELECT name FROM contributors WHERE id = ?', undef, $id);
	return $name;
}

sub contributorMbid {
	my ($class, $id) = @_;
	my ($mbid) = dbh->selectrow_array('SELECT musicbrainz_id FROM contributors WHERE id = ?', undef, $id);
	return $mbid;
}

# Find a contributor by MusicBrainz id or exact name, falling back to a
# case/accent-insensitive match. Creates it when $create is set. Doesn't use
# Slim::Schema::Contributor->add, which would split names like "Simon & Garfunkel".
sub contributorId {
	my ($class, $name, $mbid, $create) = @_;
	return unless defined $name && length $name;

	my $id;
	($id) = dbh->selectrow_array('SELECT id FROM contributors WHERE musicbrainz_id = ? ORDER BY id LIMIT 1', undef, $mbid) if $mbid;
	($id) = dbh->selectrow_array('SELECT id FROM contributors WHERE name = ? ORDER BY id LIMIT 1', undef, $name) unless $id;
	($id) = dbh->selectrow_array('SELECT id FROM contributors WHERE namesearch = ? ORDER BY id LIMIT 1', undef,
		Slim::Utils::Text::ignoreCase($name, 1)) unless $id;

	if (!$id && $create) {
		dbh->do(
			'INSERT INTO contributors (name, namesort, namesearch, musicbrainz_id) VALUES (?, ?, ?, ?)', undef,
			$name, Slim::Utils::Text::ignoreCaseArticles($name), Slim::Utils::Text::ignoreCase($name, 1), $mbid
		);
		$id = dbh->last_insert_id(undef, undef, undef, undef);
		main::INFOLOG && $log->is_info && $log->info("Created contributor '$name' ($id)");
	}

	return $id;
}

# Everything moveAlbum may change, keyed by names and track URLs rather than
# row ids, so it can be restored after a rescan has renumbered the rows.
sub snapshot {
	my ($class, $albumId) = @_;

	my ($contributor, $compilation) = dbh->selectrow_array(
		'SELECT contributors.name, albums.compilation FROM albums
		 LEFT JOIN contributors ON contributors.id = albums.contributor WHERE albums.id = ?', undef, $albumId
	);

	my $albumRoles = dbh->selectall_arrayref(
		'SELECT ca.role, c.name, c.musicbrainz_id FROM contributor_album ca
		 JOIN contributors c ON c.id = ca.contributor
		 WHERE ca.album = ? AND ca.role IN (' . ROLE_SQL . ') ORDER BY ca.role, c.id', undef, $albumId
	);

	my $trackRoles = dbh->selectall_arrayref(
		'SELECT t.url, ct.role, c.name, c.musicbrainz_id FROM contributor_track ct
		 JOIN tracks t ON t.id = ct.track
		 JOIN contributors c ON c.id = ct.contributor
		 WHERE t.album = ? AND ct.role IN (' . ROLE_SQL . ') ORDER BY t.id, ct.role, c.id', undef, $albumId
	);

	my $primary = dbh->selectall_arrayref(
		'SELECT t.url, c.name, c.musicbrainz_id FROM tracks t
		 JOIN contributors c ON c.id = t.primary_artist
		 WHERE t.album = ?', undef, $albumId
	);

	# Online ids of the album's artists, which hideIfEmpty may clear
	my %extids = map { $_->[0] => $_->[1] } @{ dbh->selectall_arrayref(
		"SELECT DISTINCT c.name, c.extid FROM contributor_album ca
		 JOIN contributors c ON c.id = ca.contributor
		 WHERE ca.album = ? AND ca.role IN (" . ROLE_SQL . ") AND c.extid IS NOT NULL AND c.extid != ''", undef, $albumId
	) };

	return {
		contributor => $contributor,
		compilation => $compilation ? 1 : 0,
		extids      => \%extids,
		albumRoles  => $albumRoles,
		trackRoles  => $trackRoles,
		primary     => $primary,
	};
}

# Every contributor id with one of these names (exact or case/accent-insensitive).
sub contributorIdsByName {
	my ($class, @names) = @_;

	my %ids;
	for my $name (grep { defined && length } @names) {
		$ids{$_} = 1 for @{ dbh->selectcol_arrayref(
			'SELECT id FROM contributors WHERE name = ? OR namesearch = ?', undef,
			$name, Slim::Utils::Text::ignoreCase($name, 1)
		) };
	}

	return keys %ids;
}

# Move the album's album artist(s) to $toId. @alsoFrom are more contributors
# to move away: the override's original artists. They're needed because an
# online-library refresh (Spotty) re-adds the original artist's ARTIST and
# TRACKARTIST rows while albums.contributor already points at $toId, so the
# current album artist alone no longer finds them.
# Only touches contributors that are actually on this album. Returns the number
# of artists moved away, 0 if the album is already only under $toId.
sub moveAlbum {
	my ($class, $albumId, $toId, @alsoFrom) = @_;

	my %onAlbum = map { $_ => 1 } @{ dbh->selectcol_arrayref(
		'SELECT DISTINCT contributor FROM contributor_album WHERE album = ? AND role IN (' . ROLE_SQL . ')
		 UNION SELECT DISTINCT ct.contributor FROM contributor_track ct JOIN tracks t ON t.id = ct.track
		 WHERE t.album = ? AND ct.role IN (' . ROLE_SQL . ')', undef, $albumId, $albumId
	) };

	my %from = map { $_ => 1 } $class->albumArtistIds($albumId), grep { $onAlbum{$_} } @alsoFrom;
	delete $from{$toId};
	my @from = sort { $a <=> $b } keys %from;
	return 0 unless @from;

	my $in  = join(',', ('?') x @from);
	my $dbh = dbh;

	$dbh->do(
		"INSERT OR IGNORE INTO contributor_album (role, contributor, album)
		 SELECT role, ?, album FROM contributor_album
		 WHERE album = ? AND role IN (" . ROLE_SQL . ") AND contributor IN ($in)", undef, $toId, $albumId, @from
	);
	$dbh->do(
		"DELETE FROM contributor_album WHERE album = ? AND role IN (" . ROLE_SQL . ") AND contributor IN ($in)",
		undef, $albumId, @from
	);

	# Make sure the album is listed under the new artist even if it had no
	# ALBUMARTIST rows (albums.contributor alone came from the track artist).
	$dbh->do('INSERT OR IGNORE INTO contributor_album (role, contributor, album) VALUES (5, ?, ?)', undef, $toId, $albumId);

	$dbh->do(
		"INSERT OR IGNORE INTO contributor_track (role, contributor, track)
		 SELECT ct.role, ?, ct.track FROM contributor_track ct
		 JOIN tracks t ON t.id = ct.track
		 WHERE t.album = ? AND ct.role IN (" . ROLE_SQL . ") AND ct.contributor IN ($in)", undef, $toId, $albumId, @from
	);
	$dbh->do(
		"DELETE FROM contributor_track WHERE role IN (" . ROLE_SQL . ") AND contributor IN ($in)
		 AND track IN (SELECT id FROM tracks WHERE album = ?)", undef, @from, $albumId
	);

	$dbh->do('UPDATE albums SET contributor = ?, compilation = 0 WHERE id = ?', undef, $toId, $albumId);
	$dbh->do("UPDATE tracks SET primary_artist = ? WHERE album = ? AND primary_artist IN ($in)", undef, $toId, $albumId, @from);

	$dbh->do(
		'INSERT OR IGNORE INTO library_contributor (library, contributor)
		 SELECT DISTINCT library, ? FROM library_album WHERE album = ?', undef, $toId, $albumId
	);

	$class->hideIfEmpty(@from);

	main::INFOLOG && $log->is_info && $log->info("Moved album $albumId from contributor(s) @from to $toId");

	return scalar @from;
}

# LMS lists artists that have an online id (contributors.extid, e.g. from
# Spotty) even when they have no albums ("online-only artists"), so an artist
# whose albums were all moved away would stay in the artist list with nothing
# in it. Clear the extid of such artists. Spotty may set it again on a library
# refresh; the post-scan re-apply clears it again. Returns the number cleared.
sub hideIfEmpty {
	my ($class, @ids) = @_;

	my $va = Slim::Schema->variousArtistsObject;
	my $vaId = $va ? $va->id : 0;
	my $cleared = 0;

	for my $id (grep { $_ != $vaId } @ids) {
		my ($extid) = dbh->selectrow_array('SELECT extid FROM contributors WHERE id = ?', undef, $id);
		next unless defined $extid && length $extid;

		my ($albums) = dbh->selectrow_array('SELECT COUNT(*) FROM contributor_album WHERE contributor = ?', undef, $id);
		next if $albums;

		dbh->do('UPDATE contributors SET extid = NULL WHERE id = ?', undef, $id);
		$cleared++;
		main::INFOLOG && $log->is_info && $log->info("Cleared online id $extid of contributor $id: no albums left");
	}

	return $cleared;
}

# Put back the rows captured by snapshot(). Tracks are matched by URL; rows
# for tracks that no longer exist are skipped.
sub restore {
	my ($class, $albumId, $snap) = @_;
	return 0 unless $snap && ref $snap eq 'HASH';

	my $dbh = dbh;
	my %contributor;
	my $cid = sub {
		my ($name, $mbid) = @_;
		$contributor{$name . "\0" . ($mbid // '')} //= $class->contributorId($name, $mbid, 1);
	};

	my $trackIds = { map { $_->[1] => $_->[0] } @{ $dbh->selectall_arrayref(
		'SELECT id, url FROM tracks WHERE album = ?', undef, $albumId
	) } };

	$dbh->do("DELETE FROM contributor_album WHERE album = ? AND role IN (" . ROLE_SQL . ")", undef, $albumId);
	$dbh->do(
		"DELETE FROM contributor_track WHERE role IN (" . ROLE_SQL . ") AND track IN (SELECT id FROM tracks WHERE album = ?)",
		undef, $albumId
	);

	for my $row (@{ $snap->{albumRoles} || [] }) {
		my ($role, $name, $mbid) = @$row;
		$dbh->do('INSERT OR IGNORE INTO contributor_album (role, contributor, album) VALUES (?, ?, ?)', undef,
			$role, $cid->($name, $mbid), $albumId);
	}

	for my $row (@{ $snap->{trackRoles} || [] }) {
		my ($url, $role, $name, $mbid) = @$row;
		my $track = $trackIds->{$url} or next;
		$dbh->do('INSERT OR IGNORE INTO contributor_track (role, contributor, track) VALUES (?, ?, ?)', undef,
			$role, $cid->($name, $mbid), $track);
	}

	for my $row (@{ $snap->{primary} || [] }) {
		my ($url, $name, $mbid) = @$row;
		my $track = $trackIds->{$url} or next;
		$dbh->do('UPDATE tracks SET primary_artist = ? WHERE id = ?', undef, $cid->($name, $mbid), $track);
	}

	my $main = defined $snap->{contributor} ? $cid->($snap->{contributor}) : undef;
	$dbh->do('UPDATE albums SET contributor = ?, compilation = ? WHERE id = ?', undef,
		$main, $snap->{compilation} ? 1 : 0, $albumId);

	$dbh->do(
		'INSERT OR IGNORE INTO library_contributor (library, contributor)
		 SELECT DISTINCT la.library, ca.contributor FROM library_album la
		 JOIN contributor_album ca ON ca.album = la.album WHERE la.album = ?', undef, $albumId
	);

	while (my ($name, $extid) = each %{ $snap->{extids} || {} }) {
		dbh->do("UPDATE contributors SET extid = ? WHERE name = ? AND (extid IS NULL OR extid = '')", undef, $extid, $name);
	}

	main::INFOLOG && $log->is_info && $log->info("Restored album $albumId");

	return 1;
}

# Apply every stored override to the current database, in this order: artist,
# genre, work composer, album artist, album composer, album genre, library-wide. Returns the number
# of changes. Missing albums are skipped: they may come back later.
sub applyAll {
	my ($class, $overrides, $progress) = @_;

	my $changed = 0;

	# Artist overrides (renames, merges) first, so album moves below land on the final name
	require Plugins::LibraryOverrides::Artists;
	my $artists = 'Plugins::LibraryOverrides::Artists';
	my $rules   = Plugins::LibraryOverrides::Overrides->artists;
	for my $rule (sort { ($a->{created} || 0) <=> ($b->{created} || 0) } values %$rules) {
		$changed += $artists->applyOverride($rule);
	}

	# Then genre overrides, so album genres below land on the final name
	require Plugins::LibraryOverrides::Genres;
	my $genreRules = Plugins::LibraryOverrides::Overrides->genres;
	for my $rule (sort { ($a->{created} || 0) <=> ($b->{created} || 0) } values %$genreRules) {
		$changed += Plugins::LibraryOverrides::Genres->applyOverride($rule);
	}

	# Then work composers (they follow artist overrides, and album composer
	# overrides only cover tracks outside works)
	$changed += $class->applyWorks($rules);

	for my $key (sort keys %$overrides) {
		my $o = $overrides->{$key};
		$progress->update($o->{title}) if $progress;

		my @albums = $class->findAlbums($key, $o->{title});
		if (!@albums) {
			main::INFOLOG && $log->is_info && $log->info("No album in library for override '$o->{title}' ($key)");
			next;
		}

		# The target may have been renamed or merged since
		my $toName = $artists->resolveName($o->{toArtist}, $rules);
		my $toId = $class->contributorId($toName, $toName eq $o->{toArtist} ? $o->{toMbid} : undef, 1) or next;
		my @originalIds = $class->contributorIdsByName(map { $_, $artists->resolveName($_, $rules) } @{ $o->{fromArtists} || [] });

		for my $albumId (@albums) {
			$changed++ if $class->moveAlbum($albumId, $toId, @originalIds);
		}

		$changed += $class->hideIfEmpty(@originalIds);
	}

	$changed += $class->applyComposers($rules, $progress);
	$changed += $class->applyAlbumGenres($genreRules, $progress);

	$changed += $class->resetSortNames if Plugins::LibraryOverrides::Overrides->ignoreSortTags;

	return $changed;
}

# Work composer overrides, oldest first. Returns the number of changes.
sub applyWorks {
	my ($class, $rules) = @_;

	require Plugins::LibraryOverrides::Works;
	my $works = Plugins::LibraryOverrides::Overrides->works;
	my $changed = 0;

	for my $rule (sort { ($a->{created} || 0) <=> ($b->{created} || 0) } values %$works) {
		$changed += Plugins::LibraryOverrides::Works->applyOverride($rule, $rules);
	}

	return $changed;
}

# Composer overrides. $rules are the artist overrides: the composer may have
# been renamed or merged since. Returns the number of albums changed.
sub applyComposers {
	my ($class, $rules, $progress) = @_;

	require Plugins::LibraryOverrides::Composers;
	my $artists   = 'Plugins::LibraryOverrides::Artists';
	my $overrides = Plugins::LibraryOverrides::Overrides->composers;
	my $changed   = 0;

	for my $key (sort keys %$overrides) {
		my $o = $overrides->{$key};
		$progress->update($o->{title}) if $progress;

		my @albums = $class->findAlbums($key, $o->{title}) or next;
		my $toName = $artists->resolveName($o->{toName}, $rules);
		my $toId   = $class->contributorId($toName, $toName eq $o->{toName} ? $o->{toMbid} : undef, 1) or next;

		for my $albumId (@albums) {
			$changed += Plugins::LibraryOverrides::Composers->apply($albumId, $toId);
		}
	}

	return $changed;
}

# Album genre overrides. $genreRules are the genre overrides: the genre may
# have been renamed or merged since. Returns the number of albums changed.
sub applyAlbumGenres {
	my ($class, $genreRules, $progress) = @_;

	require Plugins::LibraryOverrides::Genres;
	my $genres    = 'Plugins::LibraryOverrides::Genres';
	my $overrides = Plugins::LibraryOverrides::Overrides->albumGenres;
	my $changed   = 0;

	for my $key (sort keys %$overrides) {
		my $o = $overrides->{$key};
		$progress->update($o->{title}) if $progress;

		my @albums  = $class->findAlbums($key, $o->{title}) or next;
		my $genreId = $genres->genreId($genres->resolveName($o->{toGenre}, $genreRules), 1) or next;

		for my $albumId (@albums) {
			$changed += $genres->setAlbumGenre($albumId, $genreId);
		}
	}

	return $changed;
}

# Set every artist's sort name (contributors.namesort) to its shown name, the
# way LMS computes it when a file has no ALBUMARTISTSORT/ARTISTSORT tag
# (upper case, leading articles from Settings → Ignored Articles dropped).
# Returns the number of artists changed.
sub resetSortNames {
	my ($class) = @_;

	my $dbh  = dbh;
	my $rows = $dbh->selectall_arrayref('SELECT id, name, namesort FROM contributors');
	my $sth  = $dbh->prepare('UPDATE contributors SET namesort = ? WHERE id = ?');
	my $changed = 0;

	for my $row (@$rows) {
		my ($id, $name, $sort) = @$row;
		next unless defined $name && length $name;

		# The DB holds UTF-8 bytes; work on characters, like Contributor->add does
		utf8::decode($name);
		utf8::decode($sort) if defined $sort;

		my $want = Slim::Utils::Text::ignoreCaseArticles($name);
		next if defined $sort && $sort eq $want;

		$sth->execute($want, $id);
		$changed++;
	}

	main::INFOLOG && $log->is_info && $log->info("Reset sort names of $changed artist(s)");

	return $changed;
}

1;
