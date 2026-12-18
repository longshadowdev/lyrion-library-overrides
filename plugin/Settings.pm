package Plugins::MergeArtists::Settings;

use strict;

use base qw(Slim::Web::Settings);

use Digest::MD5 ();
use POSIX ();

use Slim::Utils::Log;
use Slim::Utils::Strings qw(cstring);

use Plugins::MergeArtists::Overrides;

my $log = logger('plugin.mergeartists');

sub name {
	return Slim::Web::HTTP::CSRF->protectName('PLUGIN_MERGEARTISTS');
}

sub page {
	return Slim::Web::HTTP::CSRF->protectURI('plugins/MergeArtists/settings/basic.html');
}

sub handler {
	my ( $class, $client, $params, $callback, @args ) = @_;

	my @messages;

	if ( $params->{saveSettings} ) {
		for (my $i = 0; defined $params->{"key$i"}; $i++) {
			next unless $params->{"remove$i"};
			push @messages, Plugins::MergeArtists::Plugin->undo($params->{"key$i"}, $client);
		}

		# Rule keys contain artist names, so the form carries a digest of them
		my %ruleKeys = map { Digest::MD5::md5_hex($_) => $_ } keys %{ Plugins::MergeArtists::Overrides->rules };
		for (my $i = 0; defined $params->{"rkey$i"}; $i++) {
			next unless $params->{"rremove$i"};
			my $key = $ruleKeys{ $params->{"rkey$i"} } or next;
			push @messages, Plugins::MergeArtists::Plugin->undoRule($key, $client);
		}

		my $ignoreSort = $params->{ignoreSortTags} ? 1 : 0;
		if ( $ignoreSort != Plugins::MergeArtists::Overrides->ignoreSortTags ) {
			Plugins::MergeArtists::Overrides->setIgnoreSortTags($ignoreSort);

			if ($ignoreSort) {
				my $changed = Plugins::MergeArtists::Plugin->resetSortNames;
				push @messages, cstring($client, 'PLUGIN_MERGEARTISTS_SORT_UPDATED', $changed);
			}
			else {
				push @messages, cstring($client, 'PLUGIN_MERGEARTISTS_SORT_RESCAN');
			}
		}

		if ( $params->{reapply} ) {
			my $changed = Plugins::MergeArtists::Plugin->reapplyAll;
			push @messages, cstring($client, 'PLUGIN_MERGEARTISTS_REAPPLIED', $changed);
		}
	}

	my $overrides = Plugins::MergeArtists::Overrides->all;

	$params->{overrides} = [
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

	my $rules = Plugins::MergeArtists::Overrides->rules;
	$params->{rules} = [
		map {
			my $r = $rules->{$_};
			{
				key     => Digest::MD5::md5_hex($_),
				from    => _show($r->{fromName}),
				to      => _show($r->{toName}),
				type    => cstring($client, $r->{type} eq 'rename' ? 'PLUGIN_MERGEARTISTS_TYPE_RENAME' : 'PLUGIN_MERGEARTISTS_TYPE_MERGE'),
				created => $r->{created} ? POSIX::strftime('%Y-%m-%d', localtime $r->{created}) : '',
			};
		}
		sort { lc($rules->{$a}{toName} // '') cmp lc($rules->{$b}{toName} // '')
			|| lc($rules->{$a}{fromName} // '') cmp lc($rules->{$b}{fromName} // '') }
		keys %$rules
	];

	$params->{ignoreSortTags} = Plugins::MergeArtists::Overrides->ignoreSortTags;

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
