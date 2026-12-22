package Plugins::LibraryOverrides::Settings;

use strict;

use base qw(Slim::Web::Settings);

use Digest::MD5 ();
use POSIX ();

use Slim::Utils::Log;
use Slim::Utils::Strings qw(cstring);

use Plugins::LibraryOverrides::Overrides;

my $log = logger('plugin.libraryoverrides');

sub name {
	return Slim::Web::HTTP::CSRF->protectName('PLUGIN_LIBRARYOVERRIDES');
}

sub page {
	return Slim::Web::HTTP::CSRF->protectURI('plugins/LibraryOverrides/settings/basic.html');
}

sub handler {
	my ( $class, $client, $params, $callback, @args ) = @_;

	my @messages;

	if ( $params->{saveSettings} ) {
		# Album-level overrides: "<kind>:<album key>"
		my %remove = (
			artist   => 'removeAlbumOverride',
			composer => 'removeComposerOverride',
			genre    => 'removeAlbumGenreOverride',
		);
		for (my $i = 0; defined $params->{"albumKey$i"}; $i++) {
			next unless $params->{"removeAlbum$i"};
			my ($kind, $key) = split /:/, $params->{"albumKey$i"}, 2;
			my $method = $remove{$kind} or next;
			push @messages, Plugins::LibraryOverrides::Plugin->$method($key, $client);
		}

		# Artist override keys contain artist names, so the form carries a digest of them
		my %artistKeys = map { Digest::MD5::md5_hex($_) => $_ } keys %{ Plugins::LibraryOverrides::Overrides->artists };
		for (my $i = 0; defined $params->{"artistKey$i"}; $i++) {
			next unless $params->{"removeArtist$i"};
			my $key = $artistKeys{ $params->{"artistKey$i"} } or next;
			push @messages, Plugins::LibraryOverrides::Plugin->removeArtistOverride($key, $client);
		}

		my %workKeys = map { Digest::MD5::md5_hex($_) => $_ } keys %{ Plugins::LibraryOverrides::Overrides->works };
		for (my $i = 0; defined $params->{"workKey$i"}; $i++) {
			next unless $params->{"removeWork$i"};
			my $key = $workKeys{ $params->{"workKey$i"} } or next;
			push @messages, Plugins::LibraryOverrides::Plugin->removeWorkOverride($key, $client);
		}

		my %genreKeys = map { Digest::MD5::md5_hex($_) => $_ } keys %{ Plugins::LibraryOverrides::Overrides->genres };
		for (my $i = 0; defined $params->{"genreKey$i"}; $i++) {
			next unless $params->{"removeGenre$i"};
			my $key = $genreKeys{ $params->{"genreKey$i"} } or next;
			push @messages, Plugins::LibraryOverrides::Plugin->removeGenreOverride($key, $client);
		}

		my $ignoreSort = $params->{ignoreSortTags} ? 1 : 0;
		if ( $ignoreSort != Plugins::LibraryOverrides::Overrides->ignoreSortTags ) {
			Plugins::LibraryOverrides::Overrides->setIgnoreSortTags($ignoreSort);

			if ($ignoreSort) {
				my $changed = Plugins::LibraryOverrides::Plugin->resetSortNames;
				push @messages, cstring($client, 'PLUGIN_LIBRARYOVERRIDES_SORT_UPDATED', $changed);
			}
			else {
				push @messages, cstring($client, 'PLUGIN_LIBRARYOVERRIDES_SORT_RESCAN');
			}
		}

		if ( $params->{reapply} ) {
			my $changed = Plugins::LibraryOverrides::Plugin->reapplyAll;
			push @messages, cstring($client, 'PLUGIN_LIBRARYOVERRIDES_REAPPLIED', $changed);
		}
	}

	my $o = 'Plugins::LibraryOverrides::Overrides';
	my @albumRows;
	for (
		[ artist   => $o->albums,      'PLUGIN_LIBRARYOVERRIDES_OVERRIDE_ALBUM_ARTIST', 'fromArtists', 'toArtist', '' ],
		[ composer => $o->composers,   'PLUGIN_LIBRARYOVERRIDES_OVERRIDE_COMPOSER',     'fromNames',   'toName',   'PLUGIN_LIBRARYOVERRIDES_NO_COMPOSER' ],
		[ genre    => $o->albumGenres, 'PLUGIN_LIBRARYOVERRIDES_OVERRIDE_GENRE',        'fromGenres',  'toGenre',  'PLUGIN_LIBRARYOVERRIDES_NO_GENRE' ],
	) {
		my ($kind, $all, $token, $fromField, $toField, $none) = @$_;
		for my $key (keys %$all) {
			my $v = $all->{$key};
			my @from = @{ $v->{$fromField} || [] };
			push @albumRows, {
				key      => "$kind:$key",
				title    => _show($v->{title}),
				override => cstring($client, $token, @from || !$none ? _show(join(', ', @from)) : cstring($client, $none), _show($v->{$toField})),
				source   => $key =~ /^ext:([^:]+)/ ? $1 : $key =~ /^mbid:/ ? 'MusicBrainz' : 'local',
				created  => $v->{created} ? POSIX::strftime('%Y-%m-%d', localtime $v->{created}) : '',
			};
		}
	}
	$params->{albumOverrides} = [ sort { lc($a->{title}) cmp lc($b->{title}) || $a->{override} cmp $b->{override} } @albumRows ];

	my $artists = Plugins::LibraryOverrides::Overrides->artists;
	$params->{artistOverrides} = [
		map {
			my $o = $artists->{$_};
			{
				key      => Digest::MD5::md5_hex($_),
				artist   => _show($o->{fromName}),
				override => cstring($client, $o->{type} eq 'rename' ? 'PLUGIN_LIBRARYOVERRIDES_RENAMED_TO' : 'PLUGIN_LIBRARYOVERRIDES_MERGED_INTO', _show($o->{toName})),
				created  => $o->{created} ? POSIX::strftime('%Y-%m-%d', localtime $o->{created}) : '',
			};
		}
		sort { lc($artists->{$a}{fromName} // '') cmp lc($artists->{$b}{fromName} // '') }
		keys %$artists
	];

	my $works = $o->works;
	$params->{workOverrides} = [
		map {
			my $w = $works->{$_};
			{
				key      => Digest::MD5::md5_hex($_),
				work     => _show($w->{title}),
				override => cstring($client, 'PLUGIN_LIBRARYOVERRIDES_OVERRIDE_WORK_COMPOSER', _show($w->{fromComposer}), _show($w->{toName})),
				created  => $w->{created} ? POSIX::strftime('%Y-%m-%d', localtime $w->{created}) : '',
			};
		}
		sort { lc($works->{$a}{title} // '') cmp lc($works->{$b}{title} // '') }
		keys %$works
	];

	my $genres = $o->genres;
	$params->{genreOverrides} = [
		map {
			my $g = $genres->{$_};
			{
				key      => Digest::MD5::md5_hex($_),
				genre    => _show($g->{fromName}),
				override => cstring($client, $g->{type} eq 'rename' ? 'PLUGIN_LIBRARYOVERRIDES_RENAMED_TO' : 'PLUGIN_LIBRARYOVERRIDES_MERGED_INTO', _show($g->{toName})),
				created  => $g->{created} ? POSIX::strftime('%Y-%m-%d', localtime $g->{created}) : '',
			};
		}
		sort { lc($genres->{$a}{fromName} // '') cmp lc($genres->{$b}{fromName} // '') }
		keys %$genres
	];

	$params->{ignoreSortTags} = Plugins::LibraryOverrides::Overrides->ignoreSortTags;

	$params->{warning} = join('<br>', map { my $m = $_ // ''; $m =~ s/&/&amp;/g; $m =~ s/</&lt;/g; $m } @messages) if @messages;

	return $class->SUPER::handler( $client, $params, $callback, @args );
}

# Stored names are UTF-8 bytes; the page wants characters.
sub _show {
	my $s = shift;
	return $s unless defined $s;
	utf8::decode($s);
	return $s;
}

1;
