package Plugins::LibraryOverrides::Works;

# Work composer overrides (LMS 9 "works"). Used by the server and the scanner,
# like Apply.pm.
#
# LMS creates a work for each WORK tag + first COMPOSER (by default only for
# tracks in your classical genres), and files it by title and composer. A work
# override gives a work another composer everywhere it appears: works with the
# same title and the original composer become (or join) the work under the
# new composer, and their tracks get exactly that composer.
#
# Stored in prefs "workOverrides", keyed by key():
#   {
#     title        => work title as first seen
#     titlesearch  => LMS's titlesearch of it (how works are matched)
#     fromComposer => the work's composer before the override
#     toName       => new composer name
#     toMbid       => new composer MusicBrainz id, if any
#     created      => epoch seconds
#     undo         => snapshot()
#   }
# Tracks not in a work are left to album composer overrides (Composers.pm).

use strict;

use Digest::MD5 qw(md5_hex);

use Slim::Schema;
use Slim::Utils::Log;
use Slim::Utils::Text;

use Plugins::LibraryOverrides::Apply;

my $log = logger('plugin.libraryoverrides');

sub dbh { Slim::Schema->dbh }

# Does this LMS have works (LMS 9+)?
my $hasWorks;
sub hasWorks {
	return $hasWorks if defined $hasWorks;
	my $dbh = dbh or return 0;
	my ($table) = $dbh->selectrow_array("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'works'");
	$hasWorks = $table && (grep { $_->[1] eq 'work' } @{ $dbh->selectall_arrayref('PRAGMA table_info(tracks)') }) ? 1 : 0;
	return $hasWorks;
}

sub key {
	my ($class, $titlesearch, $fromComposer) = @_;
	return 'work:' . md5_hex($titlesearch . "\0" . $fromComposer);
}

# LMS's titlesearch for a work title (bytes in, bytes out).
sub titlesearch {
	my ($class, $title) = @_;
	my $chars = $title;
	utf8::decode($chars);
	my $search = Slim::Utils::Text::ignoreCase($chars, 1);
	utf8::encode($search) if utf8::is_utf8($search);
	return $search;
}

# (title, titlesearch, composer id, composer name) of a work.
sub info {
	my ($class, $workId) = @_;
	return dbh->selectrow_array(
		'SELECT w.title, w.titlesearch, w.composer, c.name FROM works w LEFT JOIN contributors c ON c.id = w.composer WHERE w.id = ?',
		undef, $workId
	);
}

# The album's works: [ id, title, composer id, composer name ], by title.
sub albumWorks {
	my ($class, $albumId) = @_;
	return () unless hasWorks();
	return @{ dbh->selectall_arrayref(
		'SELECT DISTINCT w.id, w.title, w.composer, c.name FROM tracks t
		 JOIN works w ON w.id = t.work LEFT JOIN contributors c ON c.id = w.composer
		 WHERE t.album = ? ORDER BY w.titlesort, w.id', undef, $albumId
	) };
}

# SQL condition for "track not in a work" (all tracks before LMS 9).
sub noWorkSql {
	my ($class, $alias) = @_;
	return hasWorks() ? " AND $alias.work IS NULL" : '';
}

# Is every track of the work credited with exactly composer $toId?
sub tracksExactly {
	my ($class, $workId, $toId) = @_;
	my ($other) = dbh->selectrow_array(
		'SELECT COUNT(*) FROM contributor_track ct JOIN tracks t ON t.id = ct.track WHERE t.work = ? AND ct.role = 2 AND ct.contributor != ?',
		undef, $workId, $toId
	);
	my ($missing) = dbh->selectrow_array(
		'SELECT COUNT(*) FROM tracks t WHERE t.work = ? AND NOT EXISTS
		 (SELECT 1 FROM contributor_track ct WHERE ct.track = t.id AND ct.role = 2 AND ct.contributor = ?)', undef, $workId, $toId
	);
	return !$other && !$missing;
}

# Give every track of the work exactly composer $toId. Returns 1 if anything changed.
sub _setTrackComposers {
	my ($workId, $toId) = @_;
	return 0 if __PACKAGE__->tracksExactly($workId, $toId);

	my $old = dbh->selectcol_arrayref(
		'SELECT DISTINCT ct.contributor FROM contributor_track ct JOIN tracks t ON t.id = ct.track
		 WHERE t.work = ? AND ct.role = 2 AND ct.contributor != ?', undef, $workId, $toId
	);
	my $albums = dbh->selectcol_arrayref('SELECT DISTINCT album FROM tracks WHERE work = ?', undef, $workId);

	dbh->do('DELETE FROM contributor_track WHERE role = 2 AND track IN (SELECT id FROM tracks WHERE work = ?)', undef, $workId);
	dbh->do('INSERT OR IGNORE INTO contributor_track (role, contributor, track) SELECT 2, ?, id FROM tracks WHERE work = ?', undef, $toId, $workId);

	require Plugins::LibraryOverrides::Composers;
	Plugins::LibraryOverrides::Composers->syncAlbums(@$albums);
	Plugins::LibraryOverrides::Apply->hideIfEmpty(@$old);

	return 1;
}

# Works with this titlesearch: [ id, composer id, composer name ].
sub _works {
	my ($titlesearch) = @_;
	return @{ dbh->selectall_arrayref(
		'SELECT w.id, w.composer, c.name FROM works w LEFT JOIN contributors c ON c.id = w.composer
		 WHERE w.titlesearch = ? ORDER BY w.id', undef, $titlesearch
	) };
}

sub _deleteIfEmpty {
	my @ids = @_;
	for my $id (@ids) {
		my ($n) = dbh->selectrow_array('SELECT COUNT(*) FROM tracks WHERE work = ?', undef, $id);
		dbh->do('DELETE FROM works WHERE id = ?', undef, $id) unless $n;
	}
}

# Apply one work override. $artistRules are the artist overrides: either
# composer may have been renamed or merged since. Returns the number of changes.
sub applyOverride {
	my ($class, $rule, $artistRules) = @_;
	return 0 unless hasWorks();

	my $apply   = 'Plugins::LibraryOverrides::Apply';
	my $artists = 'Plugins::LibraryOverrides::Artists';
	require Plugins::LibraryOverrides::Artists;

	my $toName = $artists->resolveName($rule->{toName}, $artistRules);
	my %fromNames = map { $_ => 1 } $rule->{fromComposer}, $artists->resolveName($rule->{fromComposer}, $artistRules);

	my @works = _works($rule->{titlesearch});
	my @from  = grep { defined $_->[2] && $fromNames{ $_->[2] } && $_->[2] ne $toName } @works;
	my ($target) = map { $_->[0] } grep { defined $_->[2] && $_->[2] eq $toName } @works;
	return 0 unless @from || $target;

	my $toId = $target
		? (grep { $_->[0] == $target } @works)[0][1]
		: $apply->contributorId($toName, $toName eq $rule->{toName} ? $rule->{toMbid} : undef, 1);
	return 0 unless $toId;

	my $changed = 0;
	for my $w (@from) {
		if ($target) {
			dbh->do('UPDATE tracks SET work = ? WHERE work = ?', undef, $target, $w->[0]);
			dbh->do('DELETE FROM works WHERE id = ?', undef, $w->[0]);
		}
		else {
			dbh->do('UPDATE works SET composer = ? WHERE id = ?', undef, $toId, $w->[0]);
			$target = $w->[0];
		}
		$changed++;
		main::INFOLOG && $log->is_info && $log->info("Work $w->[0] ('$rule->{title}' by '$w->[2]') now by '$toName' (work $target)");
	}

	$changed += _setTrackComposers($target, $toId) if $target;

	return $changed;
}

# What applyOverride changes for work $workId, by track URL, for undo.
sub snapshot {
	my ($class, $workId) = @_;
	return { tracks => dbh->selectall_arrayref(
		'SELECT t.url, c.name, c.musicbrainz_id FROM tracks t
		 LEFT JOIN contributor_track ct ON ct.track = t.id AND ct.role = 2
		 LEFT JOIN contributors c ON c.id = ct.contributor
		 WHERE t.work = ? ORDER BY t.id, c.id', undef, $workId
	) };
}

# Undo a work override (already removed from prefs): put the snapshot's
# tracks back in a work by the original composer, with their composers.
sub undo {
	my ($class, $rule) = @_;
	return 0 unless hasWorks();

	my $apply  = 'Plugins::LibraryOverrides::Apply';
	my $fromId = $apply->contributorId($rule->{fromComposer}, undef, 1);

	my ($fromWork) = dbh->selectrow_array('SELECT id FROM works WHERE titlesearch = ? AND composer = ?', undef, $rule->{titlesearch}, $fromId);
	if (!$fromWork) {
		my $chars = $rule->{title};
		utf8::decode($chars);
		my $sort = Slim::Utils::Text::ignoreCaseArticles($chars);
		$sort =~ s/(\d+)/sprintf"%04d",$1/eg;    # as LMS does without a WORKSORT tag
		utf8::encode($sort) if utf8::is_utf8($sort);
		dbh->do('INSERT INTO works (composer, title, titlesort, titlesearch) VALUES (?, ?, ?, ?)', undef,
			$fromId, $rule->{title}, $sort, $rule->{titlesearch});
		$fromWork = dbh->last_insert_id(undef, undef, undef, undef);
	}

	my %tracks;
	for my $row (@{ $rule->{undo}{tracks} || [] }) {
		my ($url, $name, $mbid) = @$row;
		push @{ $tracks{$url} }, defined $name ? [ $name, $mbid ] : ();
	}

	my (%oldWorks, %albums);
	my %cid;
	for my $url (keys %tracks) {
		my ($id, $work, $album) = dbh->selectrow_array('SELECT id, work, album FROM tracks WHERE url = ?', undef, $url);
		next unless $id;
		$oldWorks{$work} = 1 if $work;
		$albums{$album} = 1;
		dbh->do('UPDATE tracks SET work = ? WHERE id = ?', undef, $fromWork, $id);
		dbh->do('DELETE FROM contributor_track WHERE role = 2 AND track = ?', undef, $id);
		for my $c (@{ $tracks{$url} }) {
			my $cid = $cid{ join("\0", map { $_ // '' } @$c) } //= $apply->contributorId(@$c, 1);
			dbh->do('INSERT OR IGNORE INTO contributor_track (role, contributor, track) VALUES (2, ?, ?)', undef, $cid, $id);
		}
	}

	require Plugins::LibraryOverrides::Composers;
	Plugins::LibraryOverrides::Composers->syncAlbums(keys %albums);
	_deleteIfEmpty(grep { $_ != $fromWork } keys %oldWorks);

	main::INFOLOG && $log->is_info && $log->info("Undid work override for '$rule->{title}' ('$rule->{fromComposer}' -> '$rule->{toName}')");

	return 1;
}

1;
