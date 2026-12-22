package Plugins::LibraryOverrides::Genres;

# Genre overrides, at two levels. Used by the server and the scanner, like Apply.pm.
#
# Album genre (prefs "albumGenreOverrides", keyed by album key): every track of
# the album gets exactly this genre.
#   { title, toGenre, fromGenres => [ ... ], undo => snapshotAlbum(), created }
#
# Genre (prefs "genreOverrides", keyed by key()): rename a genre, or merge it
# into another one. After every scan, the genre called fromName is renamed to
# toName, or merged into the genre called toName if one exists.
#   { fromName, toName, type => 'rename'|'merge', created, undo => snapshot() }
#
# LMS finds genres by namesearch (case and accents ignored) when scanning, so a
# renamed genre also picks up tracks tagged with any case variant of its new name.
# Genres left without tracks are deleted: LMS would list them otherwise.
#
# Names here are UTF-8 bytes, the form LMS's database returns them in.

use strict;

use Slim::Schema;
use Slim::Utils::Log;
use Slim::Utils::Text;

my $log = logger('plugin.libraryoverrides');

sub dbh { Slim::Schema->dbh }

sub key {
	my ($class, $fromName) = @_;
	return 'genre:' . $fromName;
}

sub name {
	my ($class, $id) = @_;
	my ($name) = dbh->selectrow_array('SELECT name FROM genres WHERE id = ?', undef, $id);
	return $name;
}

# namesort and namesearch the way Slim::Schema::Genre->add computes them, as bytes.
sub _sortSearch {
	my $chars = shift;
	utf8::decode($chars);
	my $sort   = Slim::Utils::Text::ignoreCaseArticles($chars);
	my $search = Slim::Utils::Text::ignoreCase($chars, 1);
	utf8::encode($_) for grep { utf8::is_utf8($_) } $sort, $search;
	return ($sort, $search);
}

# Ids of genres called exactly $name, except @exclude.
sub idsNamed {
	my ($class, $name, @exclude) = @_;
	return unless defined $name && length $name;

	my %skip = map { $_ => 1 } @exclude;
	return grep { !$skip{$_} } @{ dbh->selectcol_arrayref('SELECT id FROM genres WHERE name = ? ORDER BY id', undef, $name) };
}

# Id of the genre LMS would file $name under: exact name first, then the same
# namesearch (case and accents ignored). Creates it when $create is set.
sub genreId {
	my ($class, $name, $create, @exclude) = @_;
	return unless defined $name && length $name;

	my ($id) = $class->idsNamed($name, @exclude);
	my ($sort, $search) = _sortSearch($name);

	if (!$id) {
		my %skip = map { $_ => 1 } @exclude;
		($id) = grep { !$skip{$_} } @{ dbh->selectcol_arrayref('SELECT id FROM genres WHERE namesearch = ? ORDER BY id', undef, $search) };
	}

	if (!$id && $create) {
		dbh->do('INSERT INTO genres (name, namesort, namesearch) VALUES (?, ?, ?)', undef, $name, $sort, $search);
		$id = dbh->last_insert_id(undef, undef, undef, undef);
		main::INFOLOG && $log->is_info && $log->info("Created genre '$name' ($id)");
	}

	return $id;
}

sub trackCount {
	my ($class, $id) = @_;
	my ($n) = dbh->selectrow_array('SELECT COUNT(*) FROM genre_track WHERE genre = ?', undef, $id);
	return $n || 0;
}

# Genre ids of the album's tracks.
sub albumGenreIds {
	my ($class, $albumId) = @_;
	return @{ dbh->selectcol_arrayref(
		'SELECT DISTINCT gt.genre FROM genre_track gt JOIN tracks t ON t.id = gt.track WHERE t.album = ? ORDER BY gt.genre',
		undef, $albumId
	) };
}

sub albumGenreNames {
	my ($class, $albumId) = @_;
	return sort { lc($a) cmp lc($b) } grep { defined } map { $class->name($_) } $class->albumGenreIds($albumId);
}

# Delete genres (of @ids) that have no tracks left.
sub removeEmpty {
	my ($class, @ids) = @_;

	my $removed = 0;
	for my $id (@ids) {
		next if $class->trackCount($id);
		_delete($id);
		$removed++;
	}

	return $removed;
}

# Delete a genre and its rows. Don't rely on ON DELETE CASCADE: foreign keys
# are off in the scanner process, which would leave rows pointing nowhere.
sub _delete {
	my $id = shift;
	dbh->do("DELETE FROM $_ WHERE genre = ?", undef, $id) for qw(genre_track library_genre);
	dbh->do('DELETE FROM genres WHERE id = ?', undef, $id);
}

sub _addToLibraries {
	my ($genreId, $albumId) = @_;
	dbh->do(
		'INSERT OR IGNORE INTO library_genre (library, genre)
		 SELECT DISTINCT library, ? FROM library_album WHERE album = ?', undef, $genreId, $albumId
	);
}

# Does every track of the album have genre $genreId and no other?
sub isExactly {
	my ($class, $albumId, $genreId) = @_;

	my ($other) = dbh->selectrow_array(
		'SELECT COUNT(*) FROM genre_track gt JOIN tracks t ON t.id = gt.track WHERE t.album = ? AND gt.genre != ?',
		undef, $albumId, $genreId
	);
	my ($missing) = dbh->selectrow_array(
		'SELECT COUNT(*) FROM tracks t WHERE t.album = ? AND NOT EXISTS
		 (SELECT 1 FROM genre_track gt WHERE gt.track = t.id AND gt.genre = ?)', undef, $albumId, $genreId
	);

	return !$other && !$missing;
}

# Give every track of the album exactly genre $genreId.
# Idempotent: returns 0 when there's nothing to change, else 1.
sub setAlbumGenre {
	my ($class, $albumId, $genreId) = @_;

	return 0 if $class->isExactly($albumId, $genreId);

	my @old = grep { $_ != $genreId } $class->albumGenreIds($albumId);

	dbh->do('DELETE FROM genre_track WHERE track IN (SELECT id FROM tracks WHERE album = ?)', undef, $albumId);
	dbh->do('INSERT OR IGNORE INTO genre_track (genre, track) SELECT ?, id FROM tracks WHERE album = ?', undef, $genreId, $albumId);
	_addToLibraries($genreId, $albumId);

	$class->removeEmpty(@old);

	main::INFOLOG && $log->is_info && $log->info("Set genre of album $albumId to genre $genreId (was: @old)");

	return 1;
}

# The album's genres by track URL (row ids change on a rescan).
sub snapshotAlbum {
	my ($class, $albumId) = @_;
	return { tracks => dbh->selectall_arrayref(
		'SELECT t.url, g.name FROM genre_track gt JOIN tracks t ON t.id = gt.track JOIN genres g ON g.id = gt.genre
		 WHERE t.album = ? ORDER BY t.id, g.id', undef, $albumId
	) };
}

sub restoreAlbum {
	my ($class, $albumId, $snap) = @_;
	return 0 unless $snap && ref $snap eq 'HASH';

	my @was = $class->albumGenreIds($albumId);
	my %trackIds = map { $_->[1] => $_->[0] } @{ dbh->selectall_arrayref('SELECT id, url FROM tracks WHERE album = ?', undef, $albumId) };

	dbh->do('DELETE FROM genre_track WHERE track IN (SELECT id FROM tracks WHERE album = ?)', undef, $albumId);

	my %gid;
	for my $row (@{ $snap->{tracks} || [] }) {
		my ($url, $name) = @$row;
		my $track = $trackIds{$url} or next;
		my $genre = $gid{$name} //= $class->genreId($name, 1);
		dbh->do('INSERT OR IGNORE INTO genre_track (genre, track) VALUES (?, ?)', undef, $genre, $track);
	}
	_addToLibraries($_, $albumId) for values %gid;

	$class->removeEmpty(@was);

	main::INFOLOG && $log->is_info && $log->info("Restored genres of album $albumId");

	return 1;
}

# The name a chain of genre overrides leads to: "A" -> "B" -> "C" gives "C".
sub resolveName {
	my ($class, $name, $rules) = @_;

	my %seen;
	while (defined $name && !$seen{$name}++) {
		my $rule = $rules->{ $class->key($name) } or last;
		$name = $rule->{toName};
	}

	return $name;
}

# Apply one genre override. Returns the number of genres renamed or merged.
sub applyOverride {
	my ($class, $rule) = @_;

	my @from = $class->idsNamed($rule->{fromName});
	return 0 unless @from;

	my $toId = $class->genreId($rule->{toName}, 0, @from);
	my $changed = 0;

	if (!$toId) {
		$toId = shift @from;
		$class->renameGenre($toId, $rule->{toName});
		$changed++;
	}

	for my $fromId (@from) {
		$class->merge($fromId, $toId);
		$changed++;
	}

	return $changed;
}

sub renameGenre {
	my ($class, $id, $name, $namesort) = @_;

	my ($sort, $search) = _sortSearch($name);
	dbh->do('UPDATE genres SET name = ?, namesort = ?, namesearch = ? WHERE id = ?', undef, $name, $namesort // $sort, $search, $id);

	main::INFOLOG && $log->is_info && $log->info("Renamed genre $id to '$name'");
}

# Move every track of genre $fromId to $toId, then delete $fromId.
sub merge {
	my ($class, $fromId, $toId) = @_;

	dbh->do('INSERT OR IGNORE INTO genre_track (genre, track) SELECT ?, track FROM genre_track WHERE genre = ?', undef, $toId, $fromId);
	dbh->do('INSERT OR IGNORE INTO library_genre (library, genre) SELECT library, ? FROM library_genre WHERE genre = ?', undef, $toId, $fromId);
	_delete($fromId);

	main::INFOLOG && $log->is_info && $log->info("Merged genre $fromId into $toId");
}

# What merge() changes, by track URL, so undo can put it back.
sub snapshot {
	my ($class, $fromId, $toId) = @_;

	my ($namesort) = dbh->selectrow_array('SELECT namesort FROM genres WHERE id = ?', undef, $fromId);
	my $snap = { namesort => $namesort };
	return $snap unless $toId;

	$snap->{tracks} = dbh->selectall_arrayref(
		'SELECT t.url, EXISTS (SELECT 1 FROM genre_track x WHERE x.track = gt.track AND x.genre = ?)
		 FROM genre_track gt JOIN tracks t ON t.id = gt.track WHERE gt.genre = ?', undef, $toId, $fromId
	);

	return $snap;
}

# Undo a genre override (it must already be removed from prefs).
# Returns 1 if the library changed.
sub undo {
	my ($class, $rule) = @_;
	my $snap = $rule->{undo} || {};

	my ($toId) = $class->idsNamed($rule->{toName});
	$toId ||= $class->genreId($rule->{toName}) if $rule->{type} eq 'merge';
	return 0 unless $toId;

	if ($rule->{type} eq 'rename') {
		$class->renameGenre($toId, $rule->{fromName}, $snap->{namesort});
		return 1;
	}

	my $fromId = $class->genreId($rule->{fromName}, 1, $toId);
	$class->renameGenre($fromId, $rule->{fromName}, $snap->{namesort});

	my $trackId = dbh->prepare('SELECT id FROM tracks WHERE url = ?');
	for my $row (@{ $snap->{tracks} || [] }) {
		my ($url, $toHad) = @$row;
		my ($id) = dbh->selectrow_array($trackId, undef, $url);
		next unless $id;
		dbh->do('INSERT OR IGNORE INTO genre_track (genre, track) VALUES (?, ?)', undef, $fromId, $id);
		dbh->do('DELETE FROM genre_track WHERE genre = ? AND track = ?', undef, $toId, $id) unless $toHad;
	}

	dbh->do(
		'INSERT OR IGNORE INTO library_genre (library, genre)
		 SELECT DISTINCT lt.library, ? FROM library_track lt JOIN genre_track gt ON gt.track = lt.track WHERE gt.genre = ?',
		undef, $fromId, $fromId
	);
	$class->removeEmpty($fromId, $toId);

	main::INFOLOG && $log->is_info && $log->info("Un-merged genre '$rule->{fromName}' from '$rule->{toName}'");

	return 1;
}

1;
