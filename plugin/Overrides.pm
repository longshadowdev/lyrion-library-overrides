package Plugins::LibraryOverrides::Overrides;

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

my $prefs = preferences('plugin.libraryoverrides');

# artistOverrides: hash keyed by Artists::key (see Artists.pm for the fields)
$prefs->init({ albumOverrides => {}, artistOverrides => {}, ignoreSortTags => 0 });

# Sort artists by their shown name instead of ALBUMARTISTSORT/ARTISTSORT tags.
sub ignoreSortTags {
	return $prefs->get('ignoreSortTags') ? 1 : 0;
}

sub setIgnoreSortTags {
	my ($class, $on) = @_;
	$prefs->set(ignoreSortTags => $on ? 1 : 0);
	_flush();
}

sub albums {
	return _bytes($prefs->get('albumOverrides') || {});
}

sub artists {
	return _bytes($prefs->get('artistOverrides') || {});
}

sub getArtist {
	my ($class, $key) = @_;
	return unless defined $key;
	return artists()->{$key};
}

sub setArtist {
	my ($class, $key, $rule) = @_;

	my $all = artists();
	$all->{$key} = $rule;
	$prefs->set(artistOverrides => $all);
	_flush();
}

sub removeArtist {
	my ($class, $key) = @_;

	my $all = artists();
	my $removed = delete $all->{$key};
	$prefs->set(artistOverrides => $all);
	_flush();

	return $removed;
}

# Names and URLs are stored as UTF-8 bytes, the form LMS's database returns
# them in. YAML reads them back as characters (one per byte), which the
# database driver would encode a second time, so turn them back into bytes.
# Returns a copy.
sub _bytes {
	my $data = Storable::dclone(shift);
	_downgrade($data);
	return $data;
}

sub _downgrade {
	my $ref = ref $_[0];
	if ($ref eq 'HASH') {
		_downgrade($_) for values %{ $_[0] };
	}
	elsif ($ref eq 'ARRAY') {
		_downgrade($_) for @{ $_[0] };
	}
	elsif (!$ref && defined $_[0]) {
		utf8::downgrade($_[0], 1);
	}
}

sub getAlbum {
	my ($class, $key) = @_;
	return unless defined $key;
	return albums()->{$key};
}

sub setAlbum {
	my ($class, $key, $override) = @_;

	my $all = Storable::dclone(albums());
	$all->{$key} = $override;
	$prefs->set(albumOverrides => $all);
	_flush();
}

sub removeAlbum {
	my ($class, $key) = @_;

	my $all = Storable::dclone(albums());
	my $removed = delete $all->{$key};
	$prefs->set(albumOverrides => $all);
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
