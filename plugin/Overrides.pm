package Plugins::MergeArtists::Overrides;

# Stored overrides: prefs key "overrides", a hash keyed by album key
# (see Apply::albumKey):
#   {
#     title       => album title (used to find local albums again)
#     toArtist    => target artist name
#     toMbid      => target artist MusicBrainz id, if any
#     fromArtists => [ names the album was under before ]
#     undo        => Apply::snapshot() taken before the first move
#     created     => epoch seconds
#   }
#
# Only the server process writes these. The scanner reads them: it has its own
# copy of the prefs, and a write from there would be overwritten by the server.

use strict;

use Storable ();

use Slim::Utils::Prefs;

my $prefs = preferences('plugin.mergeartists');

$prefs->init({ overrides => {}, ignoreSortTags => 0 });

# Sort artists by their shown name instead of ALBUMARTISTSORT/ARTISTSORT tags.
sub ignoreSortTags {
	return $prefs->get('ignoreSortTags') ? 1 : 0;
}

sub setIgnoreSortTags {
	my ($class, $on) = @_;
	$prefs->set(ignoreSortTags => $on ? 1 : 0);
	_flush();
}

sub all {
	return $prefs->get('overrides') || {};
}

sub get {
	my ($class, $key) = @_;
	return unless defined $key;
	return all()->{$key};
}

sub set {
	my ($class, $key, $override) = @_;

	my $all = Storable::dclone(all());
	$all->{$key} = $override;
	$prefs->set(overrides => $all);
	_flush();
}

sub remove {
	my ($class, $key) = @_;

	my $all = Storable::dclone(all());
	my $removed = delete $all->{$key};
	$prefs->set(overrides => $all);
	_flush();

	return $removed;
}

# LMS writes prefs 10s after a change. Write now, so a scan started straight
# after a move or undo (separate process, reads the file) sees it.
sub _flush {
	return if main::SCANNER;
	$prefs->savenow;
}

1;
