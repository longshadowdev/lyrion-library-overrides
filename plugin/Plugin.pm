package Plugins::LibraryOverrides::Plugin;

# Library Overrides - override how albums and artists appear in the library,
# without touching tags: an album's album artist, an artist's name (rename or
# merge into another artist), and library-wide artist sort order.
#
# Adds "Library overrides…" to every album's and artist's info ("More") menu.
# Overrides are stored in prefs (Overrides.pm), applied to the library
# database straight away, and re-applied after every scan, so they survive
# rescans and work for online-library albums (Spotty etc.) whose tags can't
# be edited.
#
# This program is free software; you can redistribute it and/or
# modify it under the terms of the GNU General Public License,
# version 2.

use strict;

use base qw(Slim::Plugin::Base);

use Slim::Music::Import;
use Slim::Utils::Log;
use Slim::Utils::Strings qw(cstring);

use Plugins::LibraryOverrides::Apply;
use Plugins::LibraryOverrides::Artists;
use Plugins::LibraryOverrides::Composers;
use Plugins::LibraryOverrides::Genres;
use Plugins::LibraryOverrides::Works;
use Plugins::LibraryOverrides::Overrides;

my $log = Slim::Utils::Log->addLogCategory({
	category     => 'plugin.libraryoverrides',
	defaultLevel => 'WARN',
	description  => 'PLUGIN_LIBRARYOVERRIDES',
});

use constant MAX_RESULTS => 50;

sub initPlugin {
	my $class = shift;

	if ( main::WEBUI ) {
		require Plugins::LibraryOverrides::Settings;
		Plugins::LibraryOverrides::Settings->new();
	}

	Slim::Menu::AlbumInfo->registerInfoProvider( libraryoverrides => (
		after => 'top',
		func  => \&albumInfoMenu,
	) );

	Slim::Menu::ArtistInfo->registerInfoProvider( libraryoverrides => (
		after => 'top',
		func  => \&artistInfoMenu,
	) );

	Slim::Menu::GenreInfo->registerInfoProvider( libraryoverrides => (
		after => 'top',
		func  => \&genreInfoMenu,
	) );

	# The genre menu for apps (Material etc.), see genreInfoMenu
	Slim::Control::Request::addDispatch( ['libraryoverrides', 'items', '_index', '_quantity'], [0, 1, 1, \&cliItems] );

	# In-process rescans (auto-rescan, "rescan album") don't run post-scan
	# importers, so re-apply here too. After a full scan the importer has
	# already done it and this is a no-op.
	Slim::Control::Request::subscribe( \&reapplyAll, [['rescan'], ['done']] );

	$class->SUPER::initPlugin(@_);
}

sub getDisplayName { 'PLUGIN_LIBRARYOVERRIDES' }

sub albumInfoMenu {
	my ( $client, $url, $album ) = @_;

	return unless $album && $album->id;

	my $albumId = $album->id;
	my ($key)   = Plugins::LibraryOverrides::Apply->albumKey($albumId);
	return unless $key;

	my $override = Plugins::LibraryOverrides::Overrides->getAlbum($key);
	my %current  = map { $_ => 1 } Plugins::LibraryOverrides::Apply->albumArtistIds($albumId);
	my @items;

	if ($override) {
		push @items, {
			name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_REMOVE_ALBUM_ARTIST', _show(join(', ', @{ $override->{fromArtists} || [] }))),
			type        => 'link',
			url         => \&removeAlbumOverrideItem,
			passthrough => [{ key => $key }],
		};
	}

	for my $suggestion ( _similarArtists(\%current) ) {
		push @items, {
			name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_ALBUM_ARTIST_TO', _show($suggestion->{name})),
			type        => 'link',
			url         => \&confirmMove,
			passthrough => [{ album_id => $albumId, contributor_id => $suggestion->{id} }],
		};
	}

	push @items, {
		name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_ALBUM_ARTIST_SEARCH'),
		type        => 'search',
		url         => \&searchArtists,
		passthrough => [{ album_id => $albumId }],
	};

	push @items, _workItems($client, $albumId), _composerItems($client, $albumId, $key), _albumGenreItems($client, $albumId, $key);

	return {
		name  => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_MENU'),
		type  => 'link',
		items => \@items,
	};
}

sub searchArtists {
	my ( $client, $cb, $args, $pt ) = @_;

	my $search = Slim::Utils::Text::ignoreCase($args->{search} // '', 1);
	utf8::encode($search) if utf8::is_utf8($search);

	# Called for an album (move it) or an artist (move all its albums)
	my %current = $pt->{artist_id}
		? ($pt->{artist_id} => 1, Plugins::LibraryOverrides::Artists->_vaId => 1)
		: map { $_ => 1 } Plugins::LibraryOverrides::Apply->albumArtistIds($pt->{album_id});

	my $rows = length $search ? Slim::Schema->dbh->selectall_arrayref(q{
		SELECT c.id, c.name, COUNT(DISTINCT ca.album)
		FROM contributors c
		JOIN contributor_album ca ON ca.contributor = c.id AND ca.role IN (1, 5)
		WHERE c.namesearch LIKE ?
		GROUP BY c.id
		ORDER BY c.namesort
		LIMIT ?
	}, undef, '%' . $search . '%', MAX_RESULTS + scalar keys %current) : [];

	my @items = map {
		my ($id, $name, $albums) = @$_;
		{
			name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_ARTIST_ALBUMS', _show($name), $albums),
			type        => 'link',
			url         => $pt->{artist_id} ? \&confirmMerge : \&confirmMove,
			passthrough => [ $pt->{artist_id}
				? { artist_id => $pt->{artist_id}, contributor_id => $id }
				: { album_id => $pt->{album_id}, contributor_id => $id } ],
		};
	} grep { !$current{$_->[0]} } @$rows;

	splice @items, MAX_RESULTS if @items > MAX_RESULTS;

	@items = ({ name => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_NO_RESULTS'), type => 'text' }) unless @items;

	$cb->({ items => \@items });
}

sub confirmMove {
	my ( $client, $cb, $args, $pt ) = @_;

	my ($title) = Slim::Schema->dbh->selectrow_array('SELECT title FROM albums WHERE id = ?', undef, $pt->{album_id});
	my $to = Plugins::LibraryOverrides::Apply->contributorName($pt->{contributor_id});

	$cb->({ items => [{
		name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_CONFIRM_ALBUM_ARTIST', _show($title), _show($to)),
		type        => 'link',
		url         => \&doMove,
		passthrough => [$pt],
		nextWindow  => 'refresh',
	}] });
}

sub doMove {
	my ( $client, $cb, $args, $pt ) = @_;

	my $message = eval { __PACKAGE__->move($pt->{album_id}, $pt->{contributor_id}, $client) };
	if ($@) {
		$log->error("Moving album $pt->{album_id} failed: $@");
		$message = cstring($client, 'PLUGIN_LIBRARYOVERRIDES_FAILED', $@);
	}

	$cb->({ items => [{ name => $message, type => 'text' }] });
}

sub removeAlbumOverrideItem {
	my ( $client, $cb, $args, $pt ) = @_;

	my $message = eval { __PACKAGE__->removeAlbumOverride($pt->{key}, $client) };
	if ($@) {
		$log->error("Undoing override $pt->{key} failed: $@");
		$message = cstring($client, 'PLUGIN_LIBRARYOVERRIDES_FAILED', $@);
	}

	$cb->({ items => [{ name => $message, type => 'text' }] });
}

sub artistInfoMenu {
	my ( $client, $url, $artist ) = @_;

	return unless $artist && $artist->id;

	my $id = $artist->id;
	my $artists = 'Plugins::LibraryOverrides::Artists';
	return if $artists->isVariousArtists($id);

	my $name = Plugins::LibraryOverrides::Apply->contributorName($id);
	return unless defined $name;

	my $rules = Plugins::LibraryOverrides::Overrides->artists;
	my @items;

	# "Remove override" for artist overrides that renamed or merged other artists into this one
	for my $key (sort { lc($rules->{$a}{fromName}) cmp lc($rules->{$b}{fromName}) } grep { $rules->{$_}{toName} eq $name } keys %$rules) {
		my $rule = $rules->{$key};
		push @items, {
			name        => cstring($client, $rule->{type} eq 'rename' ? 'PLUGIN_LIBRARYOVERRIDES_REMOVE_RENAME' : 'PLUGIN_LIBRARYOVERRIDES_REMOVE_MERGE', _show($rule->{fromName})),
			type        => 'link',
			url         => \&removeArtistOverrideItem,
			passthrough => [{ key => $key }],
		};
	}

	push @items, {
		name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_RENAME'),
		type        => 'search',
		url         => \&confirmRename,
		passthrough => [{ artist_id => $id }],
	};

	for my $suggestion ( _similarArtists({ $id => 1 }) ) {
		next if $artists->isVariousArtists($suggestion->{id});
		push @items, {
			name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_MERGE_TO', _show($suggestion->{name})),
			type        => 'link',
			url         => \&confirmMerge,
			passthrough => [{ artist_id => $id, contributor_id => $suggestion->{id} }],
		};
	}

	push @items, {
		name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_MERGE_SEARCH'),
		type        => 'search',
		url         => \&searchArtists,
		passthrough => [{ artist_id => $id }],
	};

	return {
		name  => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_MENU'),
		type  => 'link',
		items => \@items,
	};
}

sub confirmRename {
	my ( $client, $cb, $args, $pt ) = @_;

	my $new = _input($args->{search});
	my $old = Plugins::LibraryOverrides::Apply->contributorName($pt->{artist_id});

	if (!length $new || !defined $old || $new eq $old) {
		$cb->({ items => [{ name => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_SAME_NAME'), type => 'text' }] });
		return;
	}

	# Renaming to an existing artist's name merges into it
	my ($existing) = Plugins::LibraryOverrides::Artists->idsNamed($new, $pt->{artist_id});
	if ($existing) {
		return confirmMerge($client, $cb, $args, { artist_id => $pt->{artist_id}, contributor_id => $existing });
	}

	$cb->({ items => [{
		name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_CONFIRM_RENAME', _show($old), _show($new)),
		type        => 'link',
		url         => \&doArtistOverride,
		passthrough => [{ artist_id => $pt->{artist_id}, new_name => $new }],
		nextWindow  => 'refresh',
	}] });
}

sub confirmMerge {
	my ( $client, $cb, $args, $pt ) = @_;

	my $apply = 'Plugins::LibraryOverrides::Apply';

	$cb->({ items => [{
		name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_CONFIRM_MERGE',
			_show($apply->contributorName($pt->{artist_id})),
			_show($apply->contributorName($pt->{contributor_id})),
			Plugins::LibraryOverrides::Artists->albumCount($pt->{artist_id})),
		type        => 'link',
		url         => \&doArtistOverride,
		passthrough => [$pt],
		nextWindow  => 'refresh',
	}] });
}

sub doArtistOverride {
	my ( $client, $cb, $args, $pt ) = @_;

	my $message = eval {
		defined $pt->{new_name}
			? __PACKAGE__->renameArtist($pt->{artist_id}, $pt->{new_name}, $client)
			: __PACKAGE__->mergeArtist($pt->{artist_id}, $pt->{contributor_id}, $client)
	};
	if ($@) {
		$log->error("Renaming or merging artist $pt->{artist_id} failed: $@");
		$message = cstring($client, 'PLUGIN_LIBRARYOVERRIDES_FAILED', $@);
	}

	$cb->({ items => [{ name => $message, type => 'text' }] });
}

sub removeArtistOverrideItem {
	my ( $client, $cb, $args, $pt ) = @_;

	my $message = eval { __PACKAGE__->removeArtistOverride($pt->{key}, $client) };
	if ($@) {
		$log->error("Undoing artist override $pt->{key} failed: $@");
		$message = cstring($client, 'PLUGIN_LIBRARYOVERRIDES_FAILED', $@);
	}

	$cb->({ items => [{ name => $message, type => 'text' }] });
}

# Rename an artist. A name that another artist already has merges into it.
sub renameArtist {
	my ( $class, $id, $newName, $client ) = @_;

	my ($existing) = Plugins::LibraryOverrides::Artists->idsNamed($newName, $id);
	return $class->mergeArtist($id, $existing, $client) if $existing;

	return $class->_addArtistOverride($id, $newName, undef, $client);
}

# Move all of an artist's albums (and every other credit) to another artist.
sub mergeArtist {
	my ( $class, $id, $toId, $client ) = @_;

	my $toName = Plugins::LibraryOverrides::Apply->contributorName($toId) // die "unknown artist $toId\n";
	die "can't merge an artist into itself\n" if $id == $toId;

	return $class->_addArtistOverride($id, $toName, $toId, $client);
}

sub _addArtistOverride {
	my ( $class, $id, $toName, $toId, $client ) = @_;

	my $artists  = 'Plugins::LibraryOverrides::Artists';
	my $fromName = Plugins::LibraryOverrides::Apply->contributorName($id) // die "unknown artist $id\n";
	die "can't change Various Artists\n" if $artists->isVariousArtists($id) || ($toId && $artists->isVariousArtists($toId));

	# Renaming or merging back to where an artist came from is an undo
	my $rules = Plugins::LibraryOverrides::Overrides->artists;
	my $back  = $artists->key($toName);
	if ($rules->{$back} && $rules->{$back}{toName} eq $fromName) {
		return $class->removeArtistOverride($back, $client);
	}

	my $albums = $artists->albumCount($id);
	my $rule = {
		fromName => $fromName,
		toName   => $toName,
		type     => $toId ? 'merge' : 'rename',
		created  => time(),
		undo     => $artists->snapshot($id, $toId),
	};

	Plugins::LibraryOverrides::Overrides->setArtist($artists->key($fromName), $rule);
	$artists->applyOverride($rule);
	_libraryChanged();

	main::INFOLOG && $log->is_info && $log->info("Added artist override: $rule->{type} '$fromName' -> '$toName'");

	return $toId
		? cstring($client, 'PLUGIN_LIBRARYOVERRIDES_ADDED_MERGE', _show($fromName), _show($toName), $albums)
		: cstring($client, 'PLUGIN_LIBRARYOVERRIDES_ADDED_RENAME', _show($fromName), _show($toName));
}

sub removeArtistOverride {
	my ( $class, $key, $client ) = @_;

	my $rule = Plugins::LibraryOverrides::Overrides->removeArtist($key)
		or return cstring($client, 'PLUGIN_LIBRARYOVERRIDES_NO_OVERRIDE');

	Plugins::LibraryOverrides::Artists->undo($rule);
	_libraryChanged();

	main::INFOLOG && $log->is_info && $log->info("Undid artist override: $rule->{type} '$rule->{fromName}' -> '$rule->{toName}'");

	return cstring($client, $rule->{type} eq 'rename' ? 'PLUGIN_LIBRARYOVERRIDES_REMOVED_RENAME' : 'PLUGIN_LIBRARYOVERRIDES_REMOVED_MERGE',
		_show($rule->{fromName}), _show($rule->{toName}));
}

# Names from the database are UTF-8 bytes; menus and messages want characters.
sub _show {
	my $s = shift;
	return $s unless defined $s;
	utf8::decode($s);
	return $s;
}

# Text typed by the user, as UTF-8 bytes like the database's names.
sub _input {
	my $s = shift // '';
	$s =~ s/^\s+|\s+$//g;
	$s =~ s/\s+/ /g;
	utf8::encode($s) if utf8::is_utf8($s);
	return $s;
}

# Move an album to a contributor, store the override and apply it.
# Returns a message for the user.
sub move {
	my ( $class, $albumId, $toId, $client ) = @_;

	my $apply = 'Plugins::LibraryOverrides::Apply';
	my ($key, $title) = $apply->albumKey($albumId) or die "unknown album $albumId\n";
	my $toName = $apply->contributorName($toId) // die "unknown artist $toId\n";

	my $existing = Plugins::LibraryOverrides::Overrides->getAlbum($key);

	# Moving back to where it came from is an undo.
	if ($existing && grep { $_ eq $toName } @{ $existing->{fromArtists} || [] }) {
		return $class->removeAlbumOverride($key, $client);
	}

	my @from = grep { $_ != $toId } $apply->albumArtistIds($albumId);
	return cstring($client, 'PLUGIN_LIBRARYOVERRIDES_ALREADY', _show($title), _show($toName)) unless @from;

	Plugins::LibraryOverrides::Overrides->setAlbum($key, {
		title       => $title,
		toArtist    => $toName,
		toMbid      => $apply->contributorMbid($toId),
		# Keep the original artist and undo data when re-targeting an album
		fromArtists => $existing ? $existing->{fromArtists} : [ map { $apply->contributorName($_) } @from ],
		undo        => $existing ? $existing->{undo}        : $apply->snapshot($albumId),
		created     => $existing ? $existing->{created}     : time(),
	});

	my @originalIds = $apply->contributorIdsByName(@{ Plugins::LibraryOverrides::Overrides->getAlbum($key)->{fromArtists} || [] });
	$apply->moveAlbum($_, $toId, @originalIds) for $apply->findAlbums($key, $title);
	_libraryChanged();

	main::INFOLOG && $log->is_info && $log->info("Moved '$title' ($key) to '$toName'");

	return cstring($client, 'PLUGIN_LIBRARYOVERRIDES_ADDED_ALBUM_ARTIST', _show($title), _show($toName));
}

# Remove an override and put its album(s) back the way they were.
sub removeAlbumOverride {
	my ( $class, $key, $client ) = @_;

	my $override = Plugins::LibraryOverrides::Overrides->removeAlbum($key)
		or return cstring($client, 'PLUGIN_LIBRARYOVERRIDES_NO_OVERRIDE');

	my $apply = 'Plugins::LibraryOverrides::Apply';
	$apply->restore($_, $override->{undo}) for $apply->findAlbums($key, $override->{title});
	# An original artist that has since been renamed or merged follows its override
	Plugins::LibraryOverrides::Artists->applyOverride($_) for values %{ Plugins::LibraryOverrides::Overrides->artists };
	_libraryChanged();

	main::INFOLOG && $log->is_info && $log->info("Undid override for '$override->{title}' ($key)");

	return cstring($client, 'PLUGIN_LIBRARYOVERRIDES_REMOVED_ALBUM_ARTIST', _show($override->{title}), _show(join(', ', @{ $override->{fromArtists} || [] })));
}

sub reapplyAll {
	my $changed = eval { Plugins::LibraryOverrides::Apply->applyAll(Plugins::LibraryOverrides::Overrides->albums) };
	if ($@) {
		$log->error("Re-applying overrides failed: $@");
		return 0;
	}

	if ($changed) {
		main::INFOLOG && $log->is_info && $log->info("Re-applied overrides: $changed album(s) changed");
		_libraryChanged();
	}

	return $changed || 0;
}

sub resetSortNames {
	my $changed = eval { Plugins::LibraryOverrides::Apply->resetSortNames };
	if ($@) {
		$log->error("Resetting sort names failed: $@");
		return 0;
	}

	_libraryChanged() if $changed;

	return $changed || 0;
}

sub _libraryChanged {
	# Clients such as Material cache browse lists until the server's "last scan"
	# time changes, so bump it or they keep showing the old artists and order.
	# Written with plain SQL: Slim::Music::Import->setLastScanTime goes through
	# DBIx::Class and didn't change the stored value when called from here.
	my $dbh  = Slim::Schema->dbh;
	my $last = Slim::Music::Import->lastScanTime || 0;
	my $now  = time;
	$dbh->do("UPDATE metainformation SET value = ? WHERE name = 'lastRescanTime'", undef, $now > $last ? $now : $last + 1);

	Slim::Schema->forceCommit;
	Slim::Schema->wipeCaches;
	Slim::Control::Queries->wipeCaches if Slim::Control::Queries->can('wipeCaches');
	Slim::Control::Request::notifyFromArray(undef, ['library', 'changed', 1]);

	# Material re-reads "serverstatus" (and so the last scan time) when it's
	# pushed, which happens on any "rescan ..." notification, else only once a
	# minute. Handlers of "rescan done" (scan queue, auto-rescan) don't match this.
	Slim::Control::Request::notifyFromArray(undef, ['rescan', 'libraryoverrides']);
}

# One "Composer of "<work>"…" submenu per work on the album (LMS 9).
sub _workItems {
	my ($client, $albumId) = @_;

	return map {
		my ($workId, $title, $composerId, $composer) = @$_;
		{
			name  => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_WORK_MENU', _show($title), _show($composer // '')),
			type  => 'link',
			items => [ _workComposerItems($client, $workId) ],
		};
	} Plugins::LibraryOverrides::Works->albumWorks($albumId);
}

# Work overrides that lead to this work as it is now.
sub _workRules {
	my ($workId) = @_;

	my (undef, $ts, undef, $composer) = Plugins::LibraryOverrides::Works->info($workId);
	return unless defined $composer;

	my $rules  = Plugins::LibraryOverrides::Overrides->works;
	my $artist = Plugins::LibraryOverrides::Overrides->artists;

	return map { [ $_, $rules->{$_} ] }
		sort { $rules->{$a}{created} <=> $rules->{$b}{created} }
		grep { $rules->{$_}{titlesearch} eq $ts && Plugins::LibraryOverrides::Artists->resolveName($rules->{$_}{toName}, $artist) eq $composer }
		keys %$rules;
}

sub _workComposerItems {
	my ($client, $workId) = @_;
	my @items;

	my (undef, undef, $composerId) = Plugins::LibraryOverrides::Works->info($workId);

	for (_workRules($workId)) {
		my ($key, $rule) = @$_;
		push @items, {
			name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_REMOVE_WORK_COMPOSER', _show($rule->{fromComposer})),
			type        => 'link',
			url         => \&removeWorkOverrideItem,
			passthrough => [{ key => $key }],
		};
	}

	for my $suggestion ( $composerId ? _similarArtists({ $composerId => 1 }, 2) : () ) {
		push @items, {
			name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_COMPOSER_TO', _show($suggestion->{name})),
			type        => 'link',
			url         => \&confirmWorkComposer,
			passthrough => [{ work_id => $workId, contributor_id => $suggestion->{id} }],
		};
	}

	push @items, {
		name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_COMPOSER_SEARCH'),
		type        => 'search',
		url         => \&searchComposers,
		passthrough => [{ work_id => $workId }],
	};

	return @items;
}

sub confirmWorkComposer {
	my ( $client, $cb, $args, $pt ) = @_;

	my ($title) = Plugins::LibraryOverrides::Works->info($pt->{work_id});
	my $to = $pt->{contributor_id} ? Plugins::LibraryOverrides::Apply->contributorName($pt->{contributor_id}) : $pt->{new_name};

	$cb->({ items => [{
		name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_CONFIRM_WORK_COMPOSER', _show($title), _show($to)),
		type        => 'link',
		url         => \&doWorkComposer,
		passthrough => [$pt],
		nextWindow  => 'refresh',
	}] });
}

sub doWorkComposer {
	my ( $client, $cb, $args, $pt ) = @_;
	_result($cb, $client, "Setting composer of work $pt->{work_id}",
		sub { __PACKAGE__->setWorkComposer($pt->{work_id}, $pt->{contributor_id}, $pt->{new_name}, $client) });
}

sub removeWorkOverrideItem {
	my ( $client, $cb, $args, $pt ) = @_;
	_result($cb, $client, "Removing work override $pt->{key}", sub { __PACKAGE__->removeWorkOverride($pt->{key}, $client) });
}

# Give a work another composer, on every album it's on: contributor $toId, or
# a new or existing one called $newName. Stores the override and applies it.
sub setWorkComposer {
	my ( $class, $workId, $toId, $newName, $client ) = @_;

	my $apply = 'Plugins::LibraryOverrides::Apply';
	my $works = 'Plugins::LibraryOverrides::Works';
	die "this Lyrion version has no works\n" unless $works->hasWorks;

	my ($title, $ts, $composerId, $composer) = $works->info($workId);
	die "unknown work $workId\n" unless defined $title && defined $composer;

	$toId ||= $apply->contributorId($newName);
	my $toName = $toId ? $apply->contributorName($toId) : $newName;
	die "no composer given\n" unless defined $toName && length $toName;

	my @existing = _workRules($workId);

	# Going back to the original composer is an undo
	for (@existing) {
		return $class->removeWorkOverride($_->[0], $client) if $_->[1]{fromComposer} eq $toName;
	}

	return cstring($client, 'PLUGIN_LIBRARYOVERRIDES_ALREADY_WORK_COMPOSER', _show($title), _show($toName))
		if $toId && $toId == $composerId && $works->tracksExactly($workId, $toId);

	$toId ||= $apply->contributorId($toName, undef, 1);

	# Re-targeting an overridden work changes its override; otherwise add one
	my ($key, $rule) = @{ $existing[0] || [] };
	if ($rule) {
		$rule->{toName} = $toName;
		$rule->{toMbid} = $apply->contributorMbid($toId);
	}
	else {
		$key  = $works->key($ts, $composer);
		$rule = {
			title        => $title,
			titlesearch  => $ts,
			fromComposer => $composer,
			toName       => $toName,
			toMbid       => $apply->contributorMbid($toId),
			created      => time(),
			undo         => $works->snapshot($workId),
		};
	}

	Plugins::LibraryOverrides::Overrides->setWork($key, $rule);
	$works->applyOverride($rule, Plugins::LibraryOverrides::Overrides->artists);
	_libraryChanged();

	main::INFOLOG && $log->is_info && $log->info("Set composer of work '$title' ('$rule->{fromComposer}') to '$toName'");

	return cstring($client, 'PLUGIN_LIBRARYOVERRIDES_ADDED_WORK_COMPOSER', _show($title), _show($toName));
}

sub removeWorkOverride {
	my ( $class, $key, $client ) = @_;

	my $rule = Plugins::LibraryOverrides::Overrides->removeWork($key)
		or return cstring($client, 'PLUGIN_LIBRARYOVERRIDES_NO_OVERRIDE');

	Plugins::LibraryOverrides::Works->undo($rule);
	# An original composer that has since been renamed or merged follows its override
	Plugins::LibraryOverrides::Artists->applyOverride($_) for values %{ Plugins::LibraryOverrides::Overrides->artists };
	_libraryChanged();

	main::INFOLOG && $log->is_info && $log->info("Removed work override for '$rule->{title}' ('$rule->{fromComposer}' -> '$rule->{toName}')");

	return cstring($client, 'PLUGIN_LIBRARYOVERRIDES_REMOVED_WORK_COMPOSER', _show($rule->{title}), _show($rule->{fromComposer}));
}

# Composer items of an album's "Library overrides…" menu, for its tracks
# outside works. None if every track is part of a work.
sub _composerItems {
	my ($client, $albumId, $key) = @_;
	my @items;

	my $o = Plugins::LibraryOverrides::Overrides->getComposer($key);
	return () unless $o || Plugins::LibraryOverrides::Composers->trackCount($albumId);

	if ($o) {
		push @items, {
			name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_REMOVE_COMPOSER', _list($client, $o->{fromNames}, 'PLUGIN_LIBRARYOVERRIDES_NO_COMPOSER')),
			type        => 'link',
			url         => \&removeComposerOverrideItem,
			passthrough => [{ key => $key }],
		};
	}

	my %current = map { $_ => 1 } Plugins::LibraryOverrides::Composers->ids($albumId);
	for my $suggestion ( _similarArtists(\%current, 2) ) {
		push @items, {
			name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_COMPOSER_TO', _show($suggestion->{name})),
			type        => 'link',
			url         => \&confirmComposer,
			passthrough => [{ album_id => $albumId, contributor_id => $suggestion->{id} }],
		};
	}

	push @items, {
		name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_COMPOSER_SEARCH'),
		type        => 'search',
		url         => \&searchComposers,
		passthrough => [{ album_id => $albumId }],
	};

	# Next to "Composer of <work>…" submenus, group these the same way
	if (Plugins::LibraryOverrides::Works->albumWorks($albumId)) {
		return {
			name  => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_OTHER_TRACKS_MENU'),
			type  => 'link',
			items => \@items,
		};
	}

	return @items;
}

# Genre items of an album's "Library overrides…" menu.
sub _albumGenreItems {
	my ($client, $albumId, $key) = @_;
	my @items;

	if (my $o = Plugins::LibraryOverrides::Overrides->getAlbumGenre($key)) {
		push @items, {
			name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_REMOVE_GENRE', _list($client, $o->{fromGenres}, 'PLUGIN_LIBRARYOVERRIDES_NO_GENRE')),
			type        => 'link',
			url         => \&removeAlbumGenreOverrideItem,
			passthrough => [{ key => $key }],
		};
	}

	for my $suggestion ( _similarGenres(Plugins::LibraryOverrides::Genres->albumGenreIds($albumId)) ) {
		push @items, {
			name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_GENRE_TO', _show($suggestion->{name})),
			type        => 'link',
			url         => \&confirmAlbumGenre,
			passthrough => [{ album_id => $albumId, genre_id => $suggestion->{id} }],
		};
	}

	push @items, {
		name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_GENRE_SEARCH'),
		type        => 'search',
		url         => \&searchGenres,
		passthrough => [{ album_id => $albumId }],
	};

	return @items;
}

# The search term as UTF-8 bytes, and as LMS's namesearch form.
sub _searchTerm {
	my $term   = _input(shift);
	my $chars  = $term;
	utf8::decode($chars);
	my $search = Slim::Utils::Text::ignoreCase($chars, 1);
	utf8::encode($search) if utf8::is_utf8($search);
	return ($term, $search);
}

sub searchComposers {
	my ( $client, $cb, $args, $pt ) = @_;

	my ($term, $search) = _searchTerm($args->{search});

	# Anyone credited on a track: a composer may so far only be listed as an artist
	my $rows = length $search ? Slim::Schema->dbh->selectall_arrayref(q{
		SELECT c.id, c.name, c.namesearch
		FROM contributors c
		WHERE c.namesearch LIKE ? AND EXISTS (SELECT 1 FROM contributor_track ct WHERE ct.contributor = c.id)
		ORDER BY c.namesort
		LIMIT ?
	}, undef, '%' . $search . '%', MAX_RESULTS) : [];

	# For an album's tracks outside works, or for a work
	my $confirm = $pt->{work_id} ? \&confirmWorkComposer : \&confirmComposer;
	my %for     = $pt->{work_id} ? (work_id => $pt->{work_id}) : (album_id => $pt->{album_id});

	my @items = map { {
		name        => _show($_->[1]),
		type        => 'link',
		url         => $confirm,
		passthrough => [{ %for, contributor_id => $_->[0] }],
	} } @$rows;

	if (length $term && !grep { $_->[2] eq $search } @$rows) {
		push @items, {
			name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_NEW_COMPOSER', _show($term)),
			type        => 'link',
			url         => $confirm,
			passthrough => [{ %for, new_name => $term }],
		};
	}

	@items = ({ name => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_NO_RESULTS'), type => 'text' }) unless @items;

	$cb->({ items => \@items });
}

sub confirmComposer {
	my ( $client, $cb, $args, $pt ) = @_;

	my ($title) = Slim::Schema->dbh->selectrow_array('SELECT title FROM albums WHERE id = ?', undef, $pt->{album_id});
	my $to = $pt->{contributor_id} ? Plugins::LibraryOverrides::Apply->contributorName($pt->{contributor_id}) : $pt->{new_name};

	$cb->({ items => [{
		name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_CONFIRM_COMPOSER', _show($title), _show($to)),
		type        => 'link',
		url         => \&doComposer,
		passthrough => [$pt],
		nextWindow  => 'refresh',
	}] });
}

sub doComposer {
	my ( $client, $cb, $args, $pt ) = @_;
	_result($cb, $client, "Setting composer of album $pt->{album_id}",
		sub { __PACKAGE__->setComposer($pt->{album_id}, $pt->{contributor_id}, $pt->{new_name}, $client) });
}

sub removeComposerOverrideItem {
	my ( $client, $cb, $args, $pt ) = @_;
	_result($cb, $client, "Removing composer override $pt->{key}", sub { __PACKAGE__->removeComposerOverride($pt->{key}, $client) });
}

# Run an action and show its message (or the error) as the only item.
sub _result {
	my ($cb, $client, $what, $action) = @_;

	my $message = eval { $action->() };
	if ($@) {
		$log->error("$what failed: $@");
		$message = cstring($client, 'PLUGIN_LIBRARYOVERRIDES_FAILED', $@);
	}

	$cb->({ items => [{ name => $message, type => 'text' }] });
}

# Give every track of an album exactly one composer: contributor $toId, or a
# new or existing one called $newName. Stores the override and applies it.
sub setComposer {
	my ( $class, $albumId, $toId, $newName, $client ) = @_;

	my $apply     = 'Plugins::LibraryOverrides::Apply';
	my $composers = 'Plugins::LibraryOverrides::Composers';
	my ($key, $title) = $apply->albumKey($albumId) or die "unknown album $albumId\n";
	$toId ||= $apply->contributorId($newName);
	my $toName = $toId ? $apply->contributorName($toId) : $newName;
	die "no composer given\n" unless defined $toName && length $toName;

	my $existing = Plugins::LibraryOverrides::Overrides->getComposer($key);

	# Going back to the original composer is an undo
	if ($existing && @{ $existing->{fromNames} || [] } == 1 && $existing->{fromNames}[0] eq $toName) {
		return $class->removeComposerOverride($key, $client);
	}

	return cstring($client, 'PLUGIN_LIBRARYOVERRIDES_ALREADY_COMPOSER', _show($title), _show($toName))
		if $toId && $composers->isExactly($albumId, $toId);

	$toId ||= $apply->contributorId($toName, undef, 1);

	Plugins::LibraryOverrides::Overrides->setComposer($key, {
		title     => $title,
		toName    => $toName,
		toMbid    => $apply->contributorMbid($toId),
		fromNames => $existing ? $existing->{fromNames} : [ $composers->names($albumId) ],
		undo      => $existing ? $existing->{undo}      : $composers->snapshot($albumId),
		created   => $existing ? $existing->{created}   : time(),
	});

	$composers->apply($_, $toId) for $apply->findAlbums($key, $title);
	_libraryChanged();

	main::INFOLOG && $log->is_info && $log->info("Set composer of '$title' ($key) to '$toName'");

	return cstring($client, 'PLUGIN_LIBRARYOVERRIDES_ADDED_COMPOSER', _show($title), _show($toName));
}

sub removeComposerOverride {
	my ( $class, $key, $client ) = @_;

	my $o = Plugins::LibraryOverrides::Overrides->removeComposer($key)
		or return cstring($client, 'PLUGIN_LIBRARYOVERRIDES_NO_OVERRIDE');

	my $apply = 'Plugins::LibraryOverrides::Apply';
	Plugins::LibraryOverrides::Composers->restore($_, $o->{undo}) for $apply->findAlbums($key, $o->{title});
	# An original composer that has since been renamed or merged follows its override
	Plugins::LibraryOverrides::Artists->applyOverride($_) for values %{ Plugins::LibraryOverrides::Overrides->artists };
	_libraryChanged();

	main::INFOLOG && $log->is_info && $log->info("Removed composer override for '$o->{title}' ($key)");

	return cstring($client, 'PLUGIN_LIBRARYOVERRIDES_REMOVED_COMPOSER', _show($o->{title}),
		_list($client, $o->{fromNames}, 'PLUGIN_LIBRARYOVERRIDES_NO_COMPOSER'));
}

# Genres matching the search, for an album (set its genre) or a genre (merge it).
sub searchGenres {
	my ( $client, $cb, $args, $pt ) = @_;

	my ($term, $search) = _searchTerm($args->{search});
	my $from = $pt->{from_genre_id} || 0;

	my $rows = length $search ? Slim::Schema->dbh->selectall_arrayref(q{
		SELECT g.id, g.name, g.namesearch, COUNT(gt.track)
		FROM genres g
		JOIN genre_track gt ON gt.genre = g.id
		WHERE g.namesearch LIKE ? AND g.id != ?
		GROUP BY g.id
		ORDER BY g.namesort
		LIMIT ?
	}, undef, '%' . $search . '%', $from, MAX_RESULTS) : [];

	my @items = map { {
		name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_GENRE_TRACKS', _show($_->[1]), $_->[3]),
		type        => 'link',
		url         => $from ? \&confirmGenreMerge : \&confirmAlbumGenre,
		passthrough => [ $from
			? { from_genre_id => $from, genre_id => $_->[0] }
			: { album_id => $pt->{album_id}, genre_id => $_->[0] } ],
	} } @$rows;

	if (!$from && length $term && !grep { $_->[2] eq $search } @$rows) {
		push @items, {
			name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_NEW_GENRE', _show($term)),
			type        => 'link',
			url         => \&confirmAlbumGenre,
			passthrough => [{ album_id => $pt->{album_id}, new_name => $term }],
		};
	}

	@items = ({ name => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_NO_GENRES'), type => 'text' }) unless @items;

	$cb->({ items => \@items });
}

sub confirmAlbumGenre {
	my ( $client, $cb, $args, $pt ) = @_;

	my ($title) = Slim::Schema->dbh->selectrow_array('SELECT title FROM albums WHERE id = ?', undef, $pt->{album_id});
	my $to = $pt->{genre_id} ? Plugins::LibraryOverrides::Genres->name($pt->{genre_id}) : $pt->{new_name};

	$cb->({ items => [{
		name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_CONFIRM_GENRE', _show($title), _show($to)),
		type        => 'link',
		url         => \&doAlbumGenre,
		passthrough => [$pt],
		nextWindow  => 'refresh',
	}] });
}

sub doAlbumGenre {
	my ( $client, $cb, $args, $pt ) = @_;
	_result($cb, $client, "Setting genre of album $pt->{album_id}",
		sub { __PACKAGE__->setAlbumGenre($pt->{album_id}, $pt->{genre_id}, $pt->{new_name}, $client) });
}

sub removeAlbumGenreOverrideItem {
	my ( $client, $cb, $args, $pt ) = @_;
	_result($cb, $client, "Removing genre override $pt->{key}", sub { __PACKAGE__->removeAlbumGenreOverride($pt->{key}, $client) });
}

# Give every track of an album exactly one genre: genre $genreId, or a new or
# existing one called $newName. Stores the override and applies it.
sub setAlbumGenre {
	my ( $class, $albumId, $genreId, $newName, $client ) = @_;

	my $apply  = 'Plugins::LibraryOverrides::Apply';
	my $genres = 'Plugins::LibraryOverrides::Genres';
	my ($key, $title) = $apply->albumKey($albumId) or die "unknown album $albumId\n";
	$genreId ||= $genres->genreId($newName);
	my $toGenre = $genreId ? $genres->name($genreId) : $newName;
	die "no genre given\n" unless defined $toGenre && length $toGenre;

	my $existing = Plugins::LibraryOverrides::Overrides->getAlbumGenre($key);

	if ($existing && @{ $existing->{fromGenres} || [] } == 1 && $existing->{fromGenres}[0] eq $toGenre) {
		return $class->removeAlbumGenreOverride($key, $client);
	}

	return cstring($client, 'PLUGIN_LIBRARYOVERRIDES_ALREADY_GENRE', _show($title), _show($toGenre))
		if $genreId && $genres->isExactly($albumId, $genreId);

	my $undo = $existing ? $existing->{undo} : $genres->snapshotAlbum($albumId);
	my $from = $existing ? $existing->{fromGenres} : [ $genres->albumGenreNames($albumId) ];
	$genreId ||= $genres->genreId($toGenre, 1);

	Plugins::LibraryOverrides::Overrides->setAlbumGenre($key, {
		title      => $title,
		toGenre    => $toGenre,
		fromGenres => $from,
		undo       => $undo,
		created    => $existing ? $existing->{created} : time(),
	});

	$genres->setAlbumGenre($_, $genreId) for $apply->findAlbums($key, $title);
	_libraryChanged();

	main::INFOLOG && $log->is_info && $log->info("Set genre of '$title' ($key) to '$toGenre'");

	return cstring($client, 'PLUGIN_LIBRARYOVERRIDES_ADDED_GENRE', _show($title), _show($toGenre));
}

sub removeAlbumGenreOverride {
	my ( $class, $key, $client ) = @_;

	my $o = Plugins::LibraryOverrides::Overrides->removeAlbumGenre($key)
		or return cstring($client, 'PLUGIN_LIBRARYOVERRIDES_NO_OVERRIDE');

	my $apply = 'Plugins::LibraryOverrides::Apply';
	Plugins::LibraryOverrides::Genres->restoreAlbum($_, $o->{undo}) for $apply->findAlbums($key, $o->{title});
	# An original genre that has since been renamed or merged follows its override
	Plugins::LibraryOverrides::Genres->applyOverride($_) for values %{ Plugins::LibraryOverrides::Overrides->genres };
	_libraryChanged();

	main::INFOLOG && $log->is_info && $log->info("Removed genre override for '$o->{title}' ($key)");

	return cstring($client, 'PLUGIN_LIBRARYOVERRIDES_REMOVED_GENRE', _show($o->{title}),
		_list($client, $o->{fromGenres}, 'PLUGIN_LIBRARYOVERRIDES_NO_GENRE'));
}

sub genreInfoMenu {
	my ( $client, $url, $genre ) = @_;

	return unless $genre && $genre->id;

	my $id   = $genre->id;
	my $name = Plugins::LibraryOverrides::Genres->name($id);
	return unless defined $name;

	my $rules = Plugins::LibraryOverrides::Overrides->genres;
	my @items;

	for my $key (sort { lc($rules->{$a}{fromName}) cmp lc($rules->{$b}{fromName}) } grep { $rules->{$_}{toName} eq $name } keys %$rules) {
		my $rule = $rules->{$key};
		push @items, {
			name        => cstring($client, $rule->{type} eq 'rename' ? 'PLUGIN_LIBRARYOVERRIDES_REMOVE_RENAME' : 'PLUGIN_LIBRARYOVERRIDES_REMOVE_GENRE_MERGE', _show($rule->{fromName})),
			type        => 'link',
			url         => \&removeGenreOverrideItem,
			passthrough => [{ key => $key }],
		};
	}

	push @items, {
		name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_RENAME'),
		type        => 'search',
		url         => \&confirmGenreRename,
		passthrough => [{ from_genre_id => $id }],
	};

	for my $suggestion ( _similarGenres($id) ) {
		push @items, {
			name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_MERGE_TO', _show($suggestion->{name})),
			type        => 'link',
			url         => \&confirmGenreMerge,
			passthrough => [{ from_genre_id => $id, genre_id => $suggestion->{id} }],
		};
	}

	push @items, {
		name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_GENRE_MERGE_SEARCH'),
		type        => 'search',
		url         => \&searchGenres,
		passthrough => [{ from_genre_id => $id }],
	};

	return {
		name  => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_MENU'),
		type  => 'link',
		items => \@items,
		# Apps follow a submenu with "genreinfo items item_id:…" and no
		# genre_id, which LMS's genreinfo refuses (unlike artistinfo and
		# albuminfo, it keeps no per-connection copy of the menu). So send them
		# to our own query instead.
		jive  => { actions => { go => {
			cmd    => ['libraryoverrides', 'items'],
			params => { genre_id => $id, menu => 1 },
		} } },
	};
}

# "libraryoverrides items genre_id:<id>": a genre's "Library overrides…" menu,
# for apps. Follow-up requests (item_id:…) use the copy kept per connection.
my %cachedFeed;
sub cliItems {
	my $request = shift;

	my $genreId = $request->getParam('genre_id');
	my $conn    = $request->connectionID || '';
	my $feed;

	if ($genreId) {
		my $genre = Slim::Schema->find( Genre => $genreId ) or do {
			$request->setStatusBadParams();
			return;
		};
		$feed = genreInfoMenu($request->client, $genre->url, $genre);
		$feed->{type} = 'opml';
		$cachedFeed{$conn} = $feed;
	}
	else {
		$feed = $cachedFeed{$conn};
	}

	if (!$feed) {
		$request->setStatusBadParams();
		return;
	}

	Slim::Control::XMLBrowser::cliQuery('libraryoverrides', $feed, $request);
}

sub confirmGenreRename {
	my ( $client, $cb, $args, $pt ) = @_;

	my $genres = 'Plugins::LibraryOverrides::Genres';
	my $new = _input($args->{search});
	my $old = $genres->name($pt->{from_genre_id});

	if (!length $new || !defined $old || $new eq $old) {
		$cb->({ items => [{ name => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_SAME_NAME'), type => 'text' }] });
		return;
	}

	# Renaming to an existing genre's name merges into it
	if (my $existing = $genres->genreId($new, 0, $pt->{from_genre_id})) {
		return confirmGenreMerge($client, $cb, $args, { from_genre_id => $pt->{from_genre_id}, genre_id => $existing });
	}

	$cb->({ items => [{
		name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_CONFIRM_RENAME', _show($old), _show($new)),
		type        => 'link',
		url         => \&doGenreOverride,
		passthrough => [{ from_genre_id => $pt->{from_genre_id}, new_name => $new }],
		nextWindow  => 'refresh',
	}] });
}

sub confirmGenreMerge {
	my ( $client, $cb, $args, $pt ) = @_;

	my $genres = 'Plugins::LibraryOverrides::Genres';

	$cb->({ items => [{
		name        => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_CONFIRM_GENRE_MERGE',
			_show($genres->name($pt->{from_genre_id})), _show($genres->name($pt->{genre_id})), $genres->trackCount($pt->{from_genre_id})),
		type        => 'link',
		url         => \&doGenreOverride,
		passthrough => [$pt],
		nextWindow  => 'refresh',
	}] });
}

sub doGenreOverride {
	my ( $client, $cb, $args, $pt ) = @_;
	_result($cb, $client, "Renaming or merging genre $pt->{from_genre_id}", sub {
		defined $pt->{new_name}
			? __PACKAGE__->renameGenre($pt->{from_genre_id}, $pt->{new_name}, $client)
			: __PACKAGE__->mergeGenre($pt->{from_genre_id}, $pt->{genre_id}, $client)
	});
}

sub removeGenreOverrideItem {
	my ( $client, $cb, $args, $pt ) = @_;
	_result($cb, $client, "Removing genre override $pt->{key}", sub { __PACKAGE__->removeGenreOverride($pt->{key}, $client) });
}

# Rename a genre. A name another genre already has (ignoring case) merges into it.
sub renameGenre {
	my ( $class, $id, $newName, $client ) = @_;

	my $existing = Plugins::LibraryOverrides::Genres->genreId($newName, 0, $id);
	return $class->mergeGenre($id, $existing, $client) if $existing;

	return $class->_addGenreOverride($id, $newName, undef, $client);
}

sub mergeGenre {
	my ( $class, $id, $toId, $client ) = @_;

	my $toName = Plugins::LibraryOverrides::Genres->name($toId) // die "unknown genre $toId\n";
	die "can't merge a genre into itself\n" if $id == $toId;

	return $class->_addGenreOverride($id, $toName, $toId, $client);
}

sub _addGenreOverride {
	my ( $class, $id, $toName, $toId, $client ) = @_;

	my $genres   = 'Plugins::LibraryOverrides::Genres';
	my $fromName = $genres->name($id) // die "unknown genre $id\n";

	# Renaming or merging back to where a genre came from is an undo
	my $rules = Plugins::LibraryOverrides::Overrides->genres;
	my $back  = $genres->key($toName);
	if ($rules->{$back} && $rules->{$back}{toName} eq $fromName) {
		return $class->removeGenreOverride($back, $client);
	}

	my $tracks = $genres->trackCount($id);
	my $rule = {
		fromName => $fromName,
		toName   => $toName,
		type     => $toId ? 'merge' : 'rename',
		created  => time(),
		undo     => $genres->snapshot($id, $toId),
	};

	Plugins::LibraryOverrides::Overrides->setGenre($genres->key($fromName), $rule);
	$genres->applyOverride($rule);
	_libraryChanged();

	main::INFOLOG && $log->is_info && $log->info("Added genre override: $rule->{type} '$fromName' -> '$toName'");

	return $toId
		? cstring($client, 'PLUGIN_LIBRARYOVERRIDES_ADDED_GENRE_MERGE', _show($fromName), _show($toName), $tracks)
		: cstring($client, 'PLUGIN_LIBRARYOVERRIDES_ADDED_GENRE_RENAME', _show($fromName), _show($toName));
}

sub removeGenreOverride {
	my ( $class, $key, $client ) = @_;

	my $rule = Plugins::LibraryOverrides::Overrides->removeGenre($key)
		or return cstring($client, 'PLUGIN_LIBRARYOVERRIDES_NO_OVERRIDE');

	Plugins::LibraryOverrides::Genres->undo($rule);
	# Album genre overrides still win over the restored genre
	Plugins::LibraryOverrides::Apply->applyAlbumGenres(Plugins::LibraryOverrides::Overrides->genres);
	_libraryChanged();

	main::INFOLOG && $log->is_info && $log->info("Removed genre override: $rule->{type} '$rule->{fromName}' -> '$rule->{toName}'");

	return cstring($client, $rule->{type} eq 'rename' ? 'PLUGIN_LIBRARYOVERRIDES_REMOVED_GENRE_RENAME' : 'PLUGIN_LIBRARYOVERRIDES_REMOVED_GENRE_MERGE',
		_show($rule->{fromName}), _show($rule->{toName}));
}

# "A, B" for display, or the $none string for an empty list.
sub _list {
	my ($client, $names, $none) = @_;
	my @names = @{ $names || [] };
	return @names ? _show(join(', ', @names)) : cstring($client, $none);
}

# Genres whose names differ from one of @ids only by case, accents,
# punctuation, spacing or "&" vs "and", e.g. "Hip-Hop" / "Hip Hop".
sub _similarGenres {
	my @ids = @_;

	my $dbh = Slim::Schema->dbh;
	my %current = map { $_ => 1 } @ids;
	my %wanted;

	for my $id (@ids) {
		my ($name) = $dbh->selectrow_array('SELECT name FROM genres WHERE id = ?', undef, $id);
		my $k = _genreKey($name);
		$wanted{$k} = 1 if length $k;
	}
	return unless %wanted;

	my $rows = $dbh->selectall_arrayref('SELECT g.id, g.name, g.name FROM genres g WHERE EXISTS (SELECT 1 FROM genre_track gt WHERE gt.genre = g.id)');

	return map { { id => $_->[0], name => $_->[1] } }
		sort { lc($a->[1]) cmp lc($b->[1]) }
		grep { !$current{$_->[0]} && $wanted{ _genreKey($_->[2]) } } @$rows;
}

# From the name: LMS's namesearch drops "&".
sub _genreKey {
	my $s = shift // '';
	utf8::decode($s);
	$s =~ s/&/ and /g;
	$s = uc(Slim::Utils::Text::ignoreCase($s, 1));
	$s =~ s/[^A-Z0-9]//g;
	return $s;
}

# Artists whose names differ from the album's artist only by case, accents,
# punctuation, spacing, a leading "The" or "&" vs "and". These are the usual
# duplicates, e.g. "The Beatles" / "Beatles" or "AC/DC" / "ACDC".
sub _similarArtists {
	my ($current, @roles) = @_;
	@roles = (1, 5) unless @roles;

	my $dbh = Slim::Schema->dbh;
	my %wanted;

	for my $id (keys %$current) {
		my ($search) = $dbh->selectrow_array('SELECT name FROM contributors WHERE id = ?', undef, $id);
		my $k = _nameKey($search);
		$wanted{$k} = 1 if length $k;
	}
	return unless %wanted;

	my $rows = $dbh->selectall_arrayref(
		'SELECT DISTINCT c.id, c.name, c.name
		 FROM contributors c
		 JOIN contributor_album ca ON ca.contributor = c.id AND ca.role IN (' . join(',', map { int } @roles) . ')'
	);

	return map { { id => $_->[0], name => $_->[1] } }
		sort { lc($a->[1]) cmp lc($b->[1]) }
		grep { !$current->{$_->[0]} && $wanted{ _nameKey($_->[2]) } } @$rows;
}

# From the name: LMS's namesearch drops "&".
sub _nameKey {
	my $s = shift // '';
	utf8::decode($s);
	$s =~ s/&/ and /g;
	$s = uc(Slim::Utils::Text::ignoreCase($s, 1));
	$s =~ s/[^A-Z0-9 ]//g;
	$s =~ s/^\s*THE\s+//;
	$s =~ s/\s+//g;
	return $s;
}

1;
