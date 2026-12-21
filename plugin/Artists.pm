package Plugins::LibraryOverrides::Artists;

# Artist overrides: rename an artist, or merge it into another one ("move all
# albums"). Used by the server (menu actions, re-apply) and the scanner
# (post-scan importer), like Apply.pm.
#
# An artist override is { fromName, toName, type => 'rename'|'merge', created, undo }.
# After every scan, every contributor called exactly fromName is renamed to
# toName, or merged into the contributor called toName if one exists. A scan
# recreates the old name whenever it reads a file or online track still
# credited to it (LMS finds contributors by exact name), and the override merges
# that newcomer again.
#
# Merging re-points every reference to the old contributor, in all roles
# (album artist, track artist, composer, ...), then deletes it.
#
# Names here are UTF-8 bytes, the form LMS's database returns them in.

use strict;

use Slim::Schema;
use Slim::Utils::Log;
use Slim::Utils::Text;

use Plugins::LibraryOverrides::Apply;

my $log = logger('plugin.libraryoverrides');

sub dbh { Slim::Schema->dbh }

sub key {
	my ($class, $fromName) = @_;
	return 'artist:' . $fromName;
}

sub _vaId {
	my $va = Slim::Schema->variousArtistsObject;
	return $va ? $va->id : 0;
}

sub isVariousArtists {
	my ($class, $id) = @_;
	return $id && $id == _vaId();
}

# Ids of contributors called exactly $name, except the Various Artists one and @exclude.
sub idsNamed {
	my ($class, $name, @exclude) = @_;
	return unless defined $name && length $name;

	my %skip = map { $_ => 1 } _vaId(), @exclude;
	return grep { !$skip{$_} } @{ dbh->selectcol_arrayref(
		'SELECT id FROM contributors WHERE name = ? ORDER BY id', undef, $name
	) };
}

sub albumCount {
	my ($class, $id) = @_;
	my ($n) = dbh->selectrow_array(
		'SELECT COUNT(DISTINCT album) FROM contributor_album WHERE contributor = ? AND role IN (1, 5)', undef, $id
	);
	return $n || 0;
}

# The name a chain of artist overrides leads to: "A" -> "B" -> "C" gives "C".
sub resolveName {
	my ($class, $name, $rules) = @_;

	my %seen;
	while (defined $name && !$seen{$name}++) {
		my $rule = $rules->{ $class->key($name) } or last;
		$name = $rule->{toName};
	}

	return $name;
}

# Apply one artist override. Returns the number of contributors renamed or merged.
sub applyOverride {
	my ($class, $rule) = @_;

	my @from = $class->idsNamed($rule->{fromName});
	return 0 unless @from;

	my ($toId) = $class->idsNamed($rule->{toName}, @from);
	my $changed = 0;

	if (!$toId) {
		$toId = shift @from;
		$class->renameContributor($toId, $rule->{toName});
		$changed++;
	}

	for my $fromId (@from) {
		$class->merge($fromId, $toId);
		$changed++;
	}

	return $changed;
}

sub renameContributor {
	my ($class, $id, $name, $namesort) = @_;

	my $chars = $name;
	utf8::decode($chars);
	my $sort   = $namesort // Slim::Utils::Text::ignoreCaseArticles($chars);
	my $search = Slim::Utils::Text::ignoreCase($chars, 1);
	utf8::encode($_) for grep { utf8::is_utf8($_) } $sort, $search;

	dbh->do('UPDATE contributors SET name = ?, namesort = ?, namesearch = ? WHERE id = ?', undef,
		$name, $sort, $search, $id);

	main::INFOLOG && $log->is_info && $log->info("Renamed contributor $id to '$name'");
}

my $hasWorks;
sub _hasWorks {
	$hasWorks //= dbh->selectrow_array("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'works'") ? 1 : 0;
	return $hasWorks;
}

# Move every reference to $fromId over to $toId, then delete $fromId.
sub merge {
	my ($class, $fromId, $toId) = @_;
	my $dbh = dbh;

	for (['contributor_album', 'album'], ['contributor_track', 'track']) {
		my ($table, $col) = @$_;
		$dbh->do("INSERT OR IGNORE INTO $table (role, contributor, $col) SELECT role, ?, $col FROM $table WHERE contributor = ?",
			undef, $toId, $fromId);
		$dbh->do("DELETE FROM $table WHERE contributor = ?", undef, $fromId);
	}

	$dbh->do('UPDATE albums SET contributor = ? WHERE contributor = ?', undef, $toId, $fromId);
	$dbh->do('UPDATE tracks SET primary_artist = ? WHERE primary_artist = ?', undef, $toId, $fromId);
	# works.composer cascades on delete (foreign keys are on), so re-point it first
	$dbh->do('UPDATE works SET composer = ? WHERE composer = ?', undef, $toId, $fromId) if _hasWorks();

	$dbh->do('INSERT OR IGNORE INTO library_contributor (library, contributor) SELECT library, ? FROM library_contributor WHERE contributor = ?',
		undef, $toId, $fromId);

	# Keep the online ids (Spotify etc.), so the artist's service links still work
	my ($fromExt) = $dbh->selectrow_array('SELECT extid FROM contributors WHERE id = ?', undef, $fromId);
	my ($toExt)   = $dbh->selectrow_array('SELECT extid FROM contributors WHERE id = ?', undef, $toId);
	my $ext = _joinExtids($toExt, $fromExt);
	$dbh->do('UPDATE contributors SET extid = ? WHERE id = ?', undef, $ext, $toId) if ($ext // '') ne ($toExt // '');

	$dbh->do('DELETE FROM contributors WHERE id = ?', undef, $fromId);

	main::INFOLOG && $log->is_info && $log->info("Merged contributor $fromId into $toId");
}

sub _joinExtids {
	my %seen;
	my @ids = grep { length && !$seen{$_}++ } map { split /,/ } grep { defined } @_;
	return @ids ? join(',', @ids) : undef;
}

# What merge() changes, keyed by album keys and track URLs (row ids change on
# a rescan), so undo can put it back.
sub snapshot {
	my ($class, $fromId, $toId) = @_;
	my $dbh = dbh;

	my ($namesort, $mbid, $extid) = $dbh->selectrow_array(
		'SELECT namesort, musicbrainz_id, extid FROM contributors WHERE id = ?', undef, $fromId
	);
	my ($toExtid) = $toId ? $dbh->selectrow_array('SELECT extid FROM contributors WHERE id = ?', undef, $toId) : ();

	my %keys;
	my $albumKey = sub {
		my $id = shift;
		$keys{$id} //= [ Plugins::LibraryOverrides::Apply->albumKey($id) ];
		return @{ $keys{$id} };
	};

	my $snap = {
		namesort => $namesort,
		mbid     => $mbid,
		extid    => $extid,
		toExtid  => $toExtid,
	};

	return $snap unless $toId;    # a rename: undo just renames back

	for my $row (@{ $dbh->selectall_arrayref(
		'SELECT album, role, EXISTS (SELECT 1 FROM contributor_album x WHERE x.album = ca.album AND x.role = ca.role AND x.contributor = ?)
		 FROM contributor_album ca WHERE contributor = ?', undef, $toId, $fromId
	) }) {
		my ($album, $role, $toHad) = @$row;
		my ($key, $title) = $albumKey->($album) or next;
		push @{ $snap->{albumRoles} }, [ $key, $title, $role, $toHad ? 1 : 0 ];
	}

	$snap->{trackRoles} = $dbh->selectall_arrayref(
		'SELECT t.url, ct.role, EXISTS (SELECT 1 FROM contributor_track x WHERE x.track = ct.track AND x.role = ct.role AND x.contributor = ?)
		 FROM contributor_track ct JOIN tracks t ON t.id = ct.track WHERE ct.contributor = ?', undef, $toId, $fromId
	);

	$snap->{primary} = $dbh->selectcol_arrayref('SELECT url FROM tracks WHERE primary_artist = ?', undef, $fromId);

	$snap->{mainAlbums} = [ map { [ $albumKey->($_) ] } @{ $dbh->selectcol_arrayref(
		'SELECT id FROM albums WHERE contributor = ?', undef, $fromId
	) } ];

	return $snap;
}

# Undo an artist override (it must already be removed from prefs, or applyAll would redo it).
# Returns 1 if the library changed.
sub undo {
	my ($class, $rule) = @_;
	my $snap = $rule->{undo} || {};
	my $dbh  = dbh;

	my ($toId) = $class->idsNamed($rule->{toName});
	return 0 unless $toId;

	if ($rule->{type} eq 'rename') {
		$class->renameContributor($toId, $rule->{fromName}, $snap->{namesort});
		$dbh->do('UPDATE contributors SET extid = ? WHERE id = ?', undef, $snap->{extid}, $toId) if exists $snap->{extid};
		return 1;
	}

	my ($fromId) = $class->idsNamed($rule->{fromName});
	if (!$fromId) {
		$fromId = Plugins::LibraryOverrides::Apply->contributorId($rule->{fromName}, undef, 1);
		$class->renameContributor($fromId, $rule->{fromName}, $snap->{namesort});
		$dbh->do('UPDATE contributors SET musicbrainz_id = ?, extid = ? WHERE id = ?', undef, $snap->{mbid}, $snap->{extid}, $fromId);
	}

	for my $row (@{ $snap->{albumRoles} || [] }) {
		my ($key, $title, $role, $toHad) = @$row;
		for my $album (Plugins::LibraryOverrides::Apply->findAlbums($key, $title)) {
			$dbh->do('INSERT OR IGNORE INTO contributor_album (role, contributor, album) VALUES (?, ?, ?)', undef, $role, $fromId, $album);
			$dbh->do('DELETE FROM contributor_album WHERE role = ? AND contributor = ? AND album = ?', undef, $role, $toId, $album) unless $toHad;
		}
	}

	my $trackId = $dbh->prepare('SELECT id FROM tracks WHERE url = ?');
	my $track = sub { my ($id) = $dbh->selectrow_array($trackId, undef, shift); $id };

	for my $row (@{ $snap->{trackRoles} || [] }) {
		my ($url, $role, $toHad) = @$row;
		my $id = $track->($url) or next;
		$dbh->do('INSERT OR IGNORE INTO contributor_track (role, contributor, track) VALUES (?, ?, ?)', undef, $role, $fromId, $id);
		$dbh->do('DELETE FROM contributor_track WHERE role = ? AND contributor = ? AND track = ?', undef, $role, $toId, $id) unless $toHad;
	}

	for my $url (@{ $snap->{primary} || [] }) {
		$dbh->do('UPDATE tracks SET primary_artist = ? WHERE url = ?', undef, $fromId, $url);
	}

	for my $row (@{ $snap->{mainAlbums} || [] }) {
		$dbh->do('UPDATE albums SET contributor = ? WHERE id = ?', undef, $fromId, $_)
			for Plugins::LibraryOverrides::Apply->findAlbums(@$row);
	}

	$dbh->do('UPDATE contributors SET extid = ? WHERE id = ?', undef, $snap->{toExtid}, $toId) if exists $snap->{toExtid};

	$dbh->do(
		'INSERT OR IGNORE INTO library_contributor (library, contributor)
		 SELECT DISTINCT lt.library, ? FROM library_track lt JOIN contributor_track ct ON ct.track = lt.track
		 WHERE ct.contributor = ?', undef, $fromId, $fromId
	);

	main::INFOLOG && $log->is_info && $log->info("Un-merged '$rule->{fromName}' from '$rule->{toName}'");

	return 1;
}

1;
