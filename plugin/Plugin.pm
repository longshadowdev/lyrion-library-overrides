package Plugins::MergeArtists::Plugin;

# Merge Artists - move a release to a different album artist.
#
# Adds "Move to another artist…" to every album's info ("More") menu. A move
# is stored as an override keyed by a stable album key, applied to the
# library database straight away, and re-applied after every scan, so it
# survives rescans and works for online-library albums (Spotty etc.) whose
# tags can't be edited.
#
# This program is free software; you can redistribute it and/or
# modify it under the terms of the GNU General Public License,
# version 2.

use strict;

use base qw(Slim::Plugin::Base);

use Slim::Music::Import;
use Slim::Utils::Log;
use Slim::Utils::Strings qw(cstring);

use Plugins::MergeArtists::Apply;
use Plugins::MergeArtists::Overrides;

my $log = Slim::Utils::Log->addLogCategory({
	category     => 'plugin.mergeartists',
	defaultLevel => 'WARN',
	description  => 'PLUGIN_MERGEARTISTS',
});

use constant MAX_RESULTS => 50;

sub initPlugin {
	my $class = shift;

	if ( main::WEBUI ) {
		require Plugins::MergeArtists::Settings;
		Plugins::MergeArtists::Settings->new();
	}

	Slim::Menu::AlbumInfo->registerInfoProvider( mergeartists => (
		after => 'top',
		func  => \&albumInfoMenu,
	) );

	# In-process rescans (auto-rescan, "rescan album") don't run post-scan
	# importers, so re-apply here too. After a full scan the importer has
	# already done it and this is a no-op.
	Slim::Control::Request::subscribe( \&reapplyAll, [['rescan'], ['done']] );

	$class->SUPER::initPlugin(@_);
}

sub getDisplayName { 'PLUGIN_MERGEARTISTS' }

sub albumInfoMenu {
	my ( $client, $url, $album ) = @_;

	return unless $album && $album->id;

	my $albumId = $album->id;
	my ($key)   = Plugins::MergeArtists::Apply->albumKey($albumId);
	return unless $key;

	my $override = Plugins::MergeArtists::Overrides->get($key);
	my %current  = map { $_ => 1 } Plugins::MergeArtists::Apply->albumArtistIds($albumId);
	my @items;

	if ($override) {
		push @items, {
			name        => cstring($client, 'PLUGIN_MERGEARTISTS_UNDO', join(', ', @{ $override->{fromArtists} || [] })),
			type        => 'link',
			url         => \&undoMove,
			passthrough => [{ key => $key }],
		};
	}

	for my $suggestion ( _similarArtists(\%current) ) {
		push @items, {
			name        => cstring($client, 'PLUGIN_MERGEARTISTS_MOVE_TO', $suggestion->{name}),
			type        => 'link',
			url         => \&confirmMove,
			passthrough => [{ album_id => $albumId, contributor_id => $suggestion->{id} }],
		};
	}

	push @items, {
		name        => cstring($client, 'PLUGIN_MERGEARTISTS_SEARCH'),
		type        => 'search',
		url         => \&searchArtists,
		passthrough => [{ album_id => $albumId }],
	};

	return {
		name  => cstring($client, 'PLUGIN_MERGEARTISTS_MENU'),
		type  => 'link',
		items => \@items,
	};
}

sub searchArtists {
	my ( $client, $cb, $args, $pt ) = @_;

	my $search = Slim::Utils::Text::ignoreCase($args->{search} // '', 1);
	my %current = map { $_ => 1 } Plugins::MergeArtists::Apply->albumArtistIds($pt->{album_id});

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
			name        => cstring($client, 'PLUGIN_MERGEARTISTS_ARTIST_ALBUMS', $name, $albums),
			type        => 'link',
			url         => \&confirmMove,
			passthrough => [{ album_id => $pt->{album_id}, contributor_id => $id }],
		};
	} grep { !$current{$_->[0]} } @$rows;

	splice @items, MAX_RESULTS if @items > MAX_RESULTS;

	@items = ({ name => cstring($client, 'PLUGIN_MERGEARTISTS_NO_RESULTS'), type => 'text' }) unless @items;

	$cb->({ items => \@items });
}

sub confirmMove {
	my ( $client, $cb, $args, $pt ) = @_;

	my ($title) = Slim::Schema->dbh->selectrow_array('SELECT title FROM albums WHERE id = ?', undef, $pt->{album_id});
	my $to = Plugins::MergeArtists::Apply->contributorName($pt->{contributor_id});

	$cb->({ items => [{
		name        => cstring($client, 'PLUGIN_MERGEARTISTS_CONFIRM', $title, $to),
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
		$message = cstring($client, 'PLUGIN_MERGEARTISTS_FAILED', $@);
	}

	$cb->({ items => [{ name => $message, type => 'text', showBriefly => 1 }] });
}

sub undoMove {
	my ( $client, $cb, $args, $pt ) = @_;

	my $message = eval { __PACKAGE__->undo($pt->{key}, $client) };
	if ($@) {
		$log->error("Undoing override $pt->{key} failed: $@");
		$message = cstring($client, 'PLUGIN_MERGEARTISTS_FAILED', $@);
	}

	$cb->({ items => [{ name => $message, type => 'text', showBriefly => 1 }] });
}

# Move an album to a contributor, store the override and apply it.
# Returns a message for the user.
sub move {
	my ( $class, $albumId, $toId, $client ) = @_;

	my $apply = 'Plugins::MergeArtists::Apply';
	my ($key, $title) = $apply->albumKey($albumId) or die "unknown album $albumId\n";
	my $toName = $apply->contributorName($toId) // die "unknown artist $toId\n";

	my $existing = Plugins::MergeArtists::Overrides->get($key);

	# Moving back to where it came from is an undo.
	if ($existing && grep { $_ eq $toName } @{ $existing->{fromArtists} || [] }) {
		return $class->undo($key, $client);
	}

	my @from = grep { $_ != $toId } $apply->albumArtistIds($albumId);
	return cstring($client, 'PLUGIN_MERGEARTISTS_ALREADY', $title, $toName) unless @from;

	Plugins::MergeArtists::Overrides->set($key, {
		title       => $title,
		toArtist    => $toName,
		toMbid      => $apply->contributorMbid($toId),
		# Keep the original artist and undo data when re-targeting an album
		fromArtists => $existing ? $existing->{fromArtists} : [ map { $apply->contributorName($_) } @from ],
		undo        => $existing ? $existing->{undo}        : $apply->snapshot($albumId),
		created     => $existing ? $existing->{created}     : time(),
	});

	my @originalIds = $apply->contributorIdsByName(@{ Plugins::MergeArtists::Overrides->get($key)->{fromArtists} || [] });
	$apply->moveAlbum($_, $toId, @originalIds) for $apply->findAlbums($key, $title);
	_libraryChanged();

	main::INFOLOG && $log->is_info && $log->info("Moved '$title' ($key) to '$toName'");

	return cstring($client, 'PLUGIN_MERGEARTISTS_DONE', $title, $toName);
}

# Remove an override and put its album(s) back the way they were.
sub undo {
	my ( $class, $key, $client ) = @_;

	my $override = Plugins::MergeArtists::Overrides->remove($key)
		or return cstring($client, 'PLUGIN_MERGEARTISTS_NO_OVERRIDE');

	my $apply = 'Plugins::MergeArtists::Apply';
	$apply->restore($_, $override->{undo}) for $apply->findAlbums($key, $override->{title});
	_libraryChanged();

	main::INFOLOG && $log->is_info && $log->info("Undid override for '$override->{title}' ($key)");

	return cstring($client, 'PLUGIN_MERGEARTISTS_UNDONE', $override->{title}, join(', ', @{ $override->{fromArtists} || [] }));
}

sub reapplyAll {
	my $changed = eval { Plugins::MergeArtists::Apply->applyAll(Plugins::MergeArtists::Overrides->all) };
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
	my $changed = eval { Plugins::MergeArtists::Apply->resetSortNames };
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
