package Plugins::LibraryOverrides::Importer;

# Post-scan hook, run in the scanner process after every library scan
# (including online-library-only scans for Spotty, Qobuz, Tidal, ...).
# A scan rebuilds album/artist rows from tags, so stored overrides are
# re-applied here.

use strict;

use Slim::Music::Import;
use Slim::Utils::Log;
use Slim::Utils::Progress;

use Plugins::LibraryOverrides::Apply;
use Plugins::LibraryOverrides::Overrides;

my $log = logger('plugin.libraryoverrides');

sub initPlugin {
	my $class = shift;

	# A single-folder scan is followed by "rescan done" in the server, which
	# re-applies overrides itself (see Plugin.pm).
	return if main::SCANNER && $ARGV[-1] && 'onlinelibrary' ne $ARGV[-1];

	Slim::Music::Import->addImporter( $class, {
		type   => 'post',
		weight => 95,            # before VirtualLibraries (100), so library views see the moved albums
		onlineLibraryOnly => 1,  # also after online-library-only scans
		'use'  => 1,
	} );
}

sub startScan {
	my $class = shift;

	my $o     = 'Plugins::LibraryOverrides::Overrides';
	my $count = $o->count;

	if ($count || $o->ignoreSortTags) {
		my $albumLevel = scalar(keys %{ $o->albums }) + scalar(keys %{ $o->composers }) + scalar(keys %{ $o->albumGenres });
		my $progress = $albumLevel && Slim::Utils::Progress->new({
			type  => 'importer',
			name  => 'plugin_libraryoverrides',
			total => $albumLevel,
			bar   => 1,
			every => 1,
		});

		my $changed = Plugins::LibraryOverrides::Apply->applyAll($o->albums, $progress);

		$progress->final if $progress;
		Slim::Schema->forceCommit;

		main::INFOLOG && $log->is_info && $log->info("Re-applied $count override(s), $changed album(s) changed");
	}

	Slim::Music::Import->endImporter($class);
}

1;
