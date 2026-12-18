#!/usr/bin/env perl
# End-to-end checks for Merge Artists against a live dev server with t/music
# scanned. Run by t/smoke.sh (from scripts/smoke-test.sh). Core Perl only.
#
# Library (t/music): "The Beatles" - Abbey Road, "Beatles" - Revolver (track 3
# by guest "Billy Preston"), "Daft Punk" - Homework. An online-library album
# "Discovery" by "DAFT PUNK" is inserted with t/insert-online-album.pl.
# "David Hillyard" - Test Album has ALBUMARTISTSORT "Hillyard, David".
use strict;
use warnings;

use FindBin qw($Bin);
use HTTP::Tiny;
use JSON::PP;

my $port  = $ENV{LMS_HTTP} or die "LMS_HTTP not set\n";
my $state = $ENV{LMS_STATE} or die "LMS_STATE not set\n";
my $http  = HTTP::Tiny->new(timeout => 30);
my $json  = JSON::PP->new->utf8;
my $fails = 0;

sub lms {
	my $res = $http->post("http://localhost:$port/jsonrpc.js", {
		headers => { 'Content-Type' => 'application/json' },
		content => $json->encode({ id => 1, method => 'slim.request', params => ['', [@_]] }),
	});
	die "JSON-RPC @_ failed: $res->{status} $res->{content}\n" unless $res->{success};
	return $json->decode($res->{content})->{result} || {};
}

# ($$) forces scalar context: a failed =~ in list context returns () and would
# shift the description into the condition slot.
sub ok ($$) {
	my ($cond, $what) = @_;
	print $cond ? "ok   $what\n" : "FAIL $what\n";
	$fails++ unless $cond;
	return $cond;
}

# include_online_only_artists:1 is what Material and the default browse menus
# send: it also lists artists with an online extid that have no albums.
sub artists { [ sort map { $_->{artist} } @{ lms('artists', 0, 100, 'include_online_only_artists:1')->{artists_loop} || [] } ] }
sub has_artist { my $n = shift; scalar grep { $_ eq $n } @{ artists() } }

sub album {
	my $title = shift;
	my ($a) = grep { $_->{album} eq $title } @{ lms('albums', 0, 100, 'tags:la')->{albums_loop} || [] };
	return $a;
}

sub wait_scan {
	sleep 2;
	for (1 .. 120) {
		return 1 unless lms('rescan', '?')->{_rescan};
		sleep 1;
	}
	die "scan didn't finish\n";
}

# Item id of our "Move to another artist…" entry in an album's info menu.
sub menu_id {
	my $albumId = shift;
	my ($item) = grep { $_->{name} =~ /^Move to another artist/ }
		@{ lms('albuminfo', 'items', 0, 100, "album_id:$albumId")->{loop_loop} || [] };
	return $item && $item->{id};
}

sub menu {
	my ($albumId, $itemId, @extra) = @_;
	return @{ lms('albuminfo', 'items', 0, 100, "album_id:$albumId", "item_id:$itemId", @extra)->{loop_loop} || [] };
}

sub find_item {
	my ($re, @items) = @_;
	my ($i) = grep { $_->{name} =~ $re } @items;
	return $i;
}

wait_scan();

print "== starting point\n";
ok(has_artist('Beatles') && has_artist('The Beatles'), 'library has both "Beatles" and "The Beatles"');

print "== move via suggestion\n";
my $revolver = album('Revolver') or die "Revolver not in library\n";
my $mid = menu_id($revolver->{id});
ok($mid, 'album menu has "Move to another artist…"');

my $suggestion = find_item(qr/^Move to The Beatles$/, menu($revolver->{id}, $mid));
ok($suggestion, '"The Beatles" suggested for "Beatles"');
ok(!find_item(qr/Daft Punk/, menu($revolver->{id}, $mid)), 'unrelated artists not suggested');

my ($confirm) = menu($revolver->{id}, $suggestion->{id});
ok($confirm && $confirm->{name} eq 'Move "Revolver" to The Beatles', 'confirm step names album and artist');
my ($done) = menu($revolver->{id}, $confirm->{id});
ok($done && $done->{name} =~ /^Moved "Revolver" to The Beatles/, 'move reports success');

ok(!has_artist('Beatles'), '"Beatles" gone from artists');
ok((album('Revolver') || {})->{artist} eq 'The Beatles', 'Revolver now under The Beatles');
my %trackArtists = map { $_->{title} => $_->{artist} } @{ lms('titles', 0, 100, "album_id:$revolver->{id}", 'tags:a')->{titles_loop} || [] };
ok(($trackArtists{Taxman} // '') eq 'The Beatles', 'track artist moved too');
ok(($trackArtists{'Guest Track'} // '') eq 'Billy Preston', 'guest track artist untouched');

print "== survives clear library & rescan\n";
lms('wipecache');
wait_scan();
ok(!has_artist('Beatles'), 'still merged after wipe & rescan');
ok((album('Revolver') || {})->{artist} eq 'The Beatles', 'Revolver still under The Beatles');
# The server also re-applies on "rescan done"; make sure the scanner did it first.
my $scannerLog = do { local (@ARGV, $/) = ("$state/logs/scanner.log"); <> } // '';
ok($scannerLog =~ /Importer::startScan.*Re-applied 1 override\(s\), 1 album\(s\) changed/, 'scanner-side importer re-applied the override');

print "== undo\n";
$revolver = album('Revolver');
$mid = menu_id($revolver->{id});
my $undo = find_item(qr/^Undo move \(back to Beatles\)$/, menu($revolver->{id}, $mid));
ok($undo, 'album menu offers undo');
($done) = menu($revolver->{id}, $undo->{id});
ok($done && $done->{name} =~ /is back under Beatles/, 'undo reports success');
ok(has_artist('Beatles'), '"Beatles" back after undo');
ok((album('Revolver') || {})->{artist} eq 'Beatles', 'Revolver back under Beatles');

print "== online library album (extid)\n";
my $db  = "$state/cache/library.db";
my @run = $> == 0 ? ('runuser', '-u', 'nobody', '--') : ();
my $insert = sub {
	system(@run, 'env', "LMS_DIR=$ENV{LMS_DIR}", 'LC_ALL=C.UTF-8', $^X, "-I$Bin/../scripts/lib", '-MLMSCheckEnv',
		"$Bin/insert-online-album.pl", @_, $db, 'spotify:album:TEST1', 'Discovery', 'DAFT PUNK', 'One More Time') == 0
		or die "insert-online-album.pl failed\n";
};
$insert->();
lms('rescan', 'onlinelibrary');    # sends "rescan done", wipes caches
wait_scan();
my $discovery = album('Discovery') or die "online album not in library\n";
ok($discovery->{artist} eq 'DAFT PUNK', 'online album starts under "DAFT PUNK"');

$mid = menu_id($discovery->{id});
$suggestion = find_item(qr/^Move to Daft Punk$/, menu($discovery->{id}, $mid));
ok($suggestion, '"Daft Punk" suggested (case-insensitive match)');
($confirm) = menu($discovery->{id}, $suggestion->{id});
menu($discovery->{id}, $confirm->{id});
ok((album('Discovery') || {})->{artist} eq 'Daft Punk', 'online album moved to Daft Punk');

# A fresh online import resets the artist; an online-library-only scan must re-apply.
$insert->();
lms('rescan', 'onlinelibrary');
wait_scan();
ok((album('Discovery') || {})->{artist} eq 'Daft Punk', 're-applied after online-library scan');
ok(!has_artist('DAFT PUNK'), '"DAFT PUNK" gone from artists');

# A Spotty library refresh re-adds the original artist's ARTIST/TRACKARTIST rows
# but leaves albums.contributor pointing at the new artist.
$insert->('--refresh');
lms('rescan', 'onlinelibrary');
wait_scan();
$discovery = album('Discovery');
my @albumArtists = sort map { $_->{artist} } @{ lms('artists', 0, 100, "album_id:$discovery->{id}")->{artists_loop} || [] };
ok("@albumArtists" eq 'Daft Punk', 'after a Spotty refresh the album has only the new artist (got: ' . join(', ', @albumArtists) . ')');
ok(!has_artist('DAFT PUNK'), '"DAFT PUNK" still gone after a Spotty refresh');

print "== ignore artist sort tags\n";
# textkey is the first letter of the artist's sort name (the A-Z jump bar)
sub textkey {
	my $n = shift;
	my ($a) = grep { $_->{artist} eq $n } @{ lms('artists', 0, 100, 'tags:s')->{artists_loop} || [] };
	return $a ? $a->{textkey} // '' : '';
}
my $settingsUrl = "http://localhost:$port/plugins/MergeArtists/settings/basic.html";
ok(textkey('David Hillyard') eq 'H', 'ALBUMARTISTSORT "Hillyard, David" used by default');
my $lastscan = lms('serverstatus', 0, 0)->{lastscan};
my $saved = $http->post_form($settingsUrl, { saveSettings => 1, ignoreSortTags => 1 });
ok(lms('serverstatus', 0, 0)->{lastscan} > $lastscan, 'last scan time bumped, so Material drops its cached lists');
ok($saved->{success} && $saved->{content} =~ /updated the sort name of [1-9]/, 'ticking the setting resets sort names');
ok($saved->{content} =~ /name="ignoreSortTags"[^>]*checked/, 'setting shown as ticked');
ok(textkey('David Hillyard') eq 'D', '"David Hillyard" sorts under D');
ok(textkey('The Beatles') eq 'B', '"The Beatles" still sorts under B');
lms('wipecache');
wait_scan();
ok(textkey('David Hillyard') eq 'D', 'still under D after clear library and rescan');
$saved = $http->post_form($settingsUrl, { saveSettings => 1 });
ok($saved->{content} =~ /rescan everything/, 'unticking asks for a full rescan');
lms('wipecache');
wait_scan();
ok(textkey('David Hillyard') eq 'H', 'sort tag back after unticking and a full rescan');

print "== settings page\n";
my $page = $http->get("http://localhost:$port/plugins/MergeArtists/settings/basic.html");
ok($page->{success} && $page->{content} =~ /Discovery/ && $page->{content} =~ /spotify/, 'settings page lists the override');

exit($fails ? 1 : 0);
