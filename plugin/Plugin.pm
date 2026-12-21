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

# Artists whose names differ from the album's artist only by case, accents,
# punctuation, spacing, a leading "The" or "&" vs "and". These are the usual
# duplicates, e.g. "The Beatles" / "Beatles" or "AC/DC" / "ACDC".
sub _similarArtists {
	my ($current) = @_;

	my $dbh = Slim::Schema->dbh;
	my %wanted;

	for my $id (keys %$current) {
		my ($search) = $dbh->selectrow_array('SELECT namesearch FROM contributors WHERE id = ?', undef, $id);
		my $k = _nameKey($search);
		$wanted{$k} = 1 if length $k;
	}
	return unless %wanted;

	my $rows = $dbh->selectall_arrayref(q{
		SELECT DISTINCT c.id, c.name, c.namesearch
		FROM contributors c
		JOIN contributor_album ca ON ca.contributor = c.id AND ca.role IN (1, 5)
	});

	return map { { id => $_->[0], name => $_->[1] } }
		sort { lc($a->[1]) cmp lc($b->[1]) }
		grep { !$current->{$_->[0]} && $wanted{ _nameKey($_->[2]) } } @$rows;
}

sub _nameKey {
	my $s = uc(shift // '');
	$s =~ s/&/ AND /g;
	$s =~ s/[^A-Z0-9 ]//g;
	$s =~ s/^\s*THE\s+//;
	$s =~ s/\s+//g;
	return $s;
}

1;
