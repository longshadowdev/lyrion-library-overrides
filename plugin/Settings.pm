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
		for (my $i = 0; defined $params->{"albumKey$i"}; $i++) {
			next unless $params->{"removeAlbum$i"};
			push @messages, Plugins::LibraryOverrides::Plugin->removeAlbumOverride($params->{"albumKey$i"}, $client);
		}

		# Artist override keys contain artist names, so the form carries a digest of them
		my %artistKeys = map { Digest::MD5::md5_hex($_) => $_ } keys %{ Plugins::LibraryOverrides::Overrides->artists };
		for (my $i = 0; defined $params->{"artistKey$i"}; $i++) {
			next unless $params->{"removeArtist$i"};
			my $key = $artistKeys{ $params->{"artistKey$i"} } or next;
			push @messages, Plugins::LibraryOverrides::Plugin->removeArtistOverride($key, $client);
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

	my $overrides = Plugins::LibraryOverrides::Overrides->albums;

	$params->{albumOverrides} = [
		map {
			my $o = $overrides->{$_};
			{
				key     => $_,
				title   => _show($o->{title}),
				from    => _show(join(', ', @{ $o->{fromArtists} || [] })),
				to      => _show($o->{toArtist}),
				source  => /^ext:([^:]+)/ ? $1 : /^mbid:/ ? 'MusicBrainz' : 'local',
				created => $o->{created} ? POSIX::strftime('%Y-%m-%d', localtime $o->{created}) : '',
			};
		}
		sort { lc($overrides->{$a}{toArtist} // '') cmp lc($overrides->{$b}{toArtist} // '')
			|| lc($overrides->{$a}{title} // '') cmp lc($overrides->{$b}{title} // '') }
		keys %$overrides
	];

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
