#!/usr/bin/env perl
# End-to-end checks for Library Overrides against a live dev server with t/music
# scanned. Run by t/smoke.sh (from scripts/smoke-test.sh). Core Perl only.
#
# Library (t/music): "The Beatles" - Abbey Road, "Beatles" - Revolver (track 3
# by guest "Billy Preston"), "Daft Punk" - Homework. An online-library album
# "Discovery" by "DAFT PUNK" is inserted with t/insert-online-album.pl.
# "David Hillyard" - Test Album has ALBUMARTISTSORT "Hillyard, David" and a
# guest track by "Ramones". "Ramones" has two albums, "The Ramones" one.
# "Björk" - Debut is for a non-ASCII rename.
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

# Item id of our "Library overrides…" entry in an album's info menu.
sub menu_id {
	my $albumId = shift;
	my ($item) = grep { $_->{name} =~ /^Library overrides/ }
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

print "== album override: album artist via suggestion\n";
my $revolver = album('Revolver') or die "Revolver not in library\n";
my $mid = menu_id($revolver->{id});
ok($mid, 'album menu has "Move to another artist…"');

my $suggestion = find_item(qr/^Album artist \x{2192} The Beatles$/, menu($revolver->{id}, $mid));
ok($suggestion, '"The Beatles" suggested for "Beatles"');
ok(!find_item(qr/Daft Punk/, menu($revolver->{id}, $mid)), 'unrelated artists not suggested');

my ($confirm) = menu($revolver->{id}, $suggestion->{id});
ok($confirm && $confirm->{name} eq 'Set album artist of "Revolver" to The Beatles', 'confirm step names album and artist');
my ($done) = menu($revolver->{id}, $confirm->{id});
ok($done && $done->{name} =~ /^Override added: "Revolver" now has album artist The Beatles/, 'move reports success');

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

print "== album override: remove\n";
$revolver = album('Revolver');
$mid = menu_id($revolver->{id});
my $undo = find_item(qr/^Remove override: album artist \(back to Beatles\)$/, menu($revolver->{id}, $mid));
ok($undo, 'album menu offers undo');
($done) = menu($revolver->{id}, $undo->{id});
ok($done && $done->{name} =~ /^Override removed: "Revolver" has album artist Beatles again/, 'undo reports success');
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
$suggestion = find_item(qr/^Album artist \x{2192} Daft Punk$/, menu($discovery->{id}, $mid));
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

print "== artist override: merge\n";
sub artist_id {
	my $n = shift;
	my ($a) = grep { $_->{artist} eq $n } @{ lms('artists', 0, 100, 'include_online_only_artists:1')->{artists_loop} || [] };
	return $a && $a->{id};
}
sub amenu {
	my ($artistId, $itemId, @extra) = @_;
	return @{ lms('artistinfo', 'items', 0, 100, "artist_id:$artistId", ($itemId ? "item_id:$itemId" : ()), @extra)->{loop_loop} || [] };
}
# Open "Library overrides…" for an artist and return (artist id, items)
sub artist_menu {
	my $name = shift;
	my $id = artist_id($name) or return;
	my $top = find_item(qr/^Library overrides/, amenu($id)) or return;
	return ($id, amenu($id, $top->{id}));
}
sub albums_of {
	my $name = shift;
	my $id = artist_id($name) or return '';
	return join(', ', sort map { $_->{album} } @{ lms('albums', 0, 100, "artist_id:$id", 'role_id:ALBUMARTIST', 'tags:l')->{albums_loop} || [] });
}
sub track_artist {
	my $title = shift;
	my ($t) = grep { $_->{title} eq $title } @{ lms('titles', 0, 200, 'tags:a')->{titles_loop} || [] };
	return $t ? $t->{artist} : '';
}

ok(albums_of('Ramones') eq 'Road to Ruin, Rocket to Russia', '"Ramones" has two albums (got: ' . albums_of('Ramones') . ')');
ok(track_artist('Guest Song') eq 'Ramones', '"Ramones" is a guest on another album');
my ($rid, @items) = artist_menu('Ramones');
ok($rid, 'artist menu has "Library overrides…"');
my $merge = find_item(qr/^Merge into The Ramones$/, @items);
ok($merge, '"The Ramones" suggested for "Ramones"');
my ($mconfirm) = amenu($rid, $merge->{id});
ok($mconfirm && $mconfirm->{name} eq 'Merge Ramones into The Ramones (2 albums, plus every other credit)', 'merge confirm names both artists and the album count');
my ($mdone) = amenu($rid, $mconfirm->{id});
ok($mdone && $mdone->{name} =~ /^Override added: Ramones is merged into The Ramones/, 'merge reports success');
ok(!has_artist('Ramones'), '"Ramones" gone from artists');
ok(albums_of('The Ramones') eq 'Leave Home, Road to Ruin, Rocket to Russia', 'all albums under "The Ramones"');
ok(track_artist('Guest Song') eq 'The Ramones', 'guest credit on another album merged too');

lms('wipecache');
wait_scan();
ok(!has_artist('Ramones'), 'merge survives clear library & rescan');
ok(albums_of('The Ramones') eq 'Leave Home, Road to Ruin, Rocket to Russia', 'albums still under "The Ramones" after rescan');
ok(track_artist('Guest Song') eq 'The Ramones', 'guest credit still merged after rescan');

my ($trid, @titems) = artist_menu('The Ramones');
my $munfo = find_item(qr/^Remove override: Ramones merged into this artist$/, @titems);
ok($munfo, 'target artist menu offers to remove the override');
($mdone) = amenu($trid, $munfo->{id});
ok($mdone && $mdone->{name} =~ /^Override removed: Ramones is a separate artist again/, 'undo merge reports success');
ok(albums_of('Ramones') eq 'Road to Ruin, Rocket to Russia', '"Ramones" has its two albums back');
ok(albums_of('The Ramones') eq 'Leave Home', '"The Ramones" keeps only its own album');
ok(track_artist('Guest Song') eq 'Ramones', 'guest credit back');

print "== artist override: rename\n";
my $bjork = "Bj\x{f6}rk";
my $full  = "Bj\x{f6}rk Gu\x{f0}mundsd\x{f3}ttir";
my ($bid, @bitems) = artist_menu($bjork);
my $rename = find_item(qr/^Rename \(type/, @bitems);
ok($rename, 'artist menu has "Rename"');
my ($rconfirm) = amenu($bid, $rename->{id}, "search:$full");
ok($rconfirm && $rconfirm->{name} eq "Rename \"$bjork\" to \"$full\"", 'rename confirm shows old and new name (non-ASCII)');
my ($rdone) = amenu($bid, $rconfirm->{id}, "search:$full");
ok($rdone && $rdone->{name} =~ /is now called/, 'rename reports success');
ok(!has_artist($bjork) && has_artist($full), 'artist shown under the new name');
ok(albums_of($full) eq 'Debut', 'album follows the rename');
lms('wipecache');
wait_scan();
ok(!has_artist($bjork) && has_artist($full), 'rename survives clear library & rescan');
my $settings = $http->get("http://localhost:$port/plugins/LibraryOverrides/settings/basic.html");
ok($settings->{content} =~ /Ramones/ ? 0 : 1, 'undone merge no longer listed in settings');
{
	my $c = $settings->{content};
	utf8::decode($c);
	ok(index($c, $full) >= 0 && $c =~ /Renamed/, 'settings list the rename with the right characters');
}
my ($fid, @fitems) = artist_menu($full);
my $runfo = find_item(qr/^Remove override: renamed/, @fitems);
ok($runfo && $runfo->{name} eq "Remove override: renamed from $bjork", 'renamed artist offers to remove the override');
($rdone) = amenu($fid, $runfo->{id});
ok(has_artist($bjork) && !has_artist($full), 'undo rename restores the old name');

print "== rename to an existing name merges\n";
($rid, @items) = artist_menu('Ramones');
$rename = find_item(qr/^Rename \(type/, @items);
($rconfirm) = amenu($rid, $rename->{id}, 'search:The Ramones');
ok($rconfirm && $rconfirm->{name} eq 'Merge Ramones into The Ramones (2 albums, plus every other credit)', 'renaming to an existing artist offers a merge');

print "== online artist rename (extid)\n";
my $insert2 = sub {
	system(@run, 'env', "LMS_DIR=$ENV{LMS_DIR}", 'LC_ALL=C.UTF-8', $^X, "-I$Bin/../scripts/lib", '-MLMSCheckEnv',
		"$Bin/insert-online-album.pl", @_, $db, 'spotify:album:TEST2', 'London Calling', 'THE CLASH', 'Train in Vain') == 0
		or die "insert-online-album.pl failed\n";
};
$insert2->();
lms('rescan', 'onlinelibrary');
wait_scan();
my ($cid, @citems) = artist_menu('THE CLASH');
$rename = find_item(qr/^Rename \(type/, @citems);
($rconfirm) = amenu($cid, $rename->{id}, 'search:The Clash');
ok($rconfirm && $rconfirm->{name} eq 'Rename "THE CLASH" to "The Clash"', 'case-only rename of an online artist');
amenu($cid, $rconfirm->{id}, 'search:The Clash');
ok(has_artist('The Clash') && !has_artist('THE CLASH'), 'online artist renamed');
$insert2->('--refresh');
lms('rescan', 'onlinelibrary');
wait_scan();
ok(has_artist('The Clash') && !has_artist('THE CLASH'), 'still renamed after a Spotty refresh re-adds the old name');
ok(albums_of('The Clash') eq 'London Calling', 'online album under the new name');

print "== the app (Material) sees the result\n";
# Material uses the "menu:1" (jive) form, follows each item's go action on the
# same keep-alive connection (LMS caches the menu per connection), and only
# shows items in the reply: "showBriefly" messages go to the player instead.
sub jive_go {
	my ($item, $term) = @_;
	my $go = $item->{actions}{go} or return;
	my %p = %{ $go->{params} || {} };
	my @cmd = (@{ $go->{cmd} }, 0, 100, map { "$_:" . ($p{$_} eq '__TAGGEDINPUT__' ? $term : $p{$_}) } sort keys %p);
	push @cmd, 'menu:1' unless exists $p{menu};
	return @{ lms(@cmd)->{item_loop} || [] };
}
sub jive_find { my ($re, @items) = @_; my ($i) = grep { ($_->{text} // '') =~ $re } @items; $i }
{
	my $id = artist_id('Daft Punk');
	my @top = @{ lms('artistinfo', 'items', 0, 100, "artist_id:$id", 'menu:1', 'html:1')->{item_loop} || [] };
	my @sub = jive_go(jive_find(qr/^Library overrides/, @top));
	my ($confirm) = jive_go(jive_find(qr/^Rename \(type/, @sub), 'Daft Punk!');
	ok($confirm && $confirm->{text} eq 'Rename "Daft Punk" to "Daft Punk!"', 'app: rename confirm shown');
	my ($result) = jive_go($confirm);
	ok($result && ($result->{text} // '') =~ /is now called "Daft Punk!"/, 'app: result message shown as a list item');
	ok(has_artist('Daft Punk!'), 'app: artist renamed');
	@top = @{ lms('artistinfo', 'items', 0, 100, "artist_id:$id", 'menu:1', 'html:1')->{item_loop} || [] };
	@sub = jive_go(jive_find(qr/^Library overrides/, @top));
	($result) = jive_go(jive_find(qr/^Remove override: renamed/, @sub));
	ok($result && ($result->{text} // '') =~ /called "Daft Punk" again/, 'app: undo message shown');
	ok(has_artist('Daft Punk'), 'app: rename undone');
}

print "== library-wide override: ignore artist sort tags\n";
# textkey is the first letter of the artist's sort name (the A-Z jump bar)
sub textkey {
	my $n = shift;
	my ($a) = grep { $_->{artist} eq $n } @{ lms('artists', 0, 100, 'tags:s')->{artists_loop} || [] };
	return $a ? $a->{textkey} // '' : '';
}
my $settingsUrl = "http://localhost:$port/plugins/LibraryOverrides/settings/basic.html";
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
my $page = $http->get("http://localhost:$port/plugins/LibraryOverrides/settings/basic.html");
ok($page->{success} && $page->{content} =~ /Discovery/ && $page->{content} =~ /spotify/, 'settings page lists the album override');
ok($page->{content} =~ /Why overrides/ && $page->{content} =~ /MusicBrainz artist IDs/, 'settings page explains why overrides are needed');
ok($page->{content} =~ /Album overrides/ && $page->{content} =~ /Artist overrides/ && $page->{content} =~ /Library-wide overrides/, 'settings page has the three override levels');
ok($page->{content} =~ /Renamed to The Clash/, 'settings page lists the artist override');

exit($fails ? 1 : 0);
