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
# Composers: Revolver "George Harrison" / "John Lennon" (track 3 none), Abbey
# Road "Lennon-McCartney", Road to Ruin "DeeDee Ramone", Leave Home "Dee Dee
# Ramone". Genres: Revolver "Rock & Roll", Abbey Road "Rock and Roll", the
# Ramones "Punk" / "Punk Rock", Homework "Electronica", Debut "Electronic",
# Test Album "Soundtrack" (guest track "Punk").
# Works (genre Classical): "Berlin Phil" - Symphonies has "Symphony No. 5" by
# "Beethoven" (2 tracks) and "Eine kleine Nachtmusik" by "Mozart"; "Vienna
# Phil" - Live has "Symphony No. 5" by "Ludwig van Beethoven" and "Encore"
# (no work, composer "Traditional").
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

print "== album override: composer\n";
sub track {
	my $title = shift;
	my ($t) = grep { $_->{title} eq $title } @{ lms('titles', 0, 200, 'tags:aAg')->{titles_loop} || [] };
	return $t || {};
}
sub composers { [ sort map { $_->{artist} } @{ lms('artists', 0, 100, 'role_id:COMPOSER')->{artists_loop} || [] } ] }
sub has_composer { my $n = shift; scalar grep { $_ eq $n } @{ composers() } }
# Open "Library overrides…" for an album and return (album id, items)
sub album_menu {
	my $a = album(shift) or return;
	my $m = menu_id($a->{id}) or return;
	return ($a->{id}, menu($a->{id}, $m));
}
# Follow an item, then its confirm step; returns the result item.
# After a search step, don't send search: again: LMS puts the term into the
# result items' ids, and a second one would be appended to it.
sub confirm_and_do {
	my ($id, $item, @search) = @_;
	my ($confirm) = menu($id, $item->{id}, @search);
	my ($result)  = menu($id, $confirm->{id}, @search);
	return ($confirm, $result);
}

ok(track('I Wanna Be Sedated')->{composer} eq 'DeeDee Ramone', 'starting point: Road to Ruin composer is "DeeDee Ramone" (got: ' . (track('I Wanna Be Sedated')->{composer} // '') . ')');
my ($aid, @aitems) = album_menu('Road to Ruin');
my $csugg = find_item(qr/^Composer \x{2192} Dee Dee Ramone$/, @aitems);
ok($csugg, '"Dee Dee Ramone" suggested as composer for "DeeDee Ramone"');
my ($cconfirm, $cdone) = confirm_and_do($aid, $csugg);
ok($cconfirm && $cconfirm->{name} eq 'Set composer of "Road to Ruin" to Dee Dee Ramone', 'composer confirm names album and composer');
ok($cdone && $cdone->{name} =~ /^Override added: "Road to Ruin" now has composer Dee Dee Ramone/, 'composer override reports success');
ok(track('I Wanna Be Sedated')->{composer} eq 'Dee Dee Ramone', 'track composer replaced');
ok(!has_composer('DeeDee Ramone'), '"DeeDee Ramone" gone from composers');

# Search, picking an existing contributor; replaces every track's composer, including one with none
($aid, @aitems) = album_menu('Revolver');
my $csearch = find_item(qr/^Composer \x{2192} \x{2026} \(search/, @aitems);
ok($csearch && $csearch->{type} eq 'search', 'album menu has a composer search');
my @cresults = menu($aid, $csearch->{id}, 'search:lennon');
ok(find_item(qr/^John Lennon$/, @cresults) && find_item(qr/^Lennon-McCartney$/, @cresults), 'composer search finds "John Lennon" and "Lennon-McCartney"');
ok(find_item(qr/^New composer "lennon"$/, @cresults), 'composer search offers a new name');
my $pick = find_item(qr/^Lennon-McCartney$/, @cresults);
my ($pconfirm) = menu($aid, $pick->{id});
($cdone) = menu($aid, $pconfirm->{id});
ok($cdone && $cdone->{name} =~ /now has composer Lennon-McCartney/, 'composer set from search');
ok(join(',', map { track($_)->{composer} // '' } 'Taxman', 'Eleanor Rigby', 'Guest Track') eq 'Lennon-McCartney,Lennon-McCartney,Lennon-McCartney', 'every Revolver track has exactly the new composer');
ok(!has_composer('George Harrison') && !has_composer('John Lennon'), 'old composers gone from composers');

# A name nobody has yet
($aid, @aitems) = album_menu('Homework');
$csearch = find_item(qr/^Composer \x{2192} \x{2026} \(search/, @aitems);
my $newc = find_item(qr/^New composer "Thomas Bangalter"$/, menu($aid, $csearch->{id}, 'search:Thomas Bangalter'));
ok($newc, 'typing an unknown name offers "New composer"');
($cconfirm) = menu($aid, $newc->{id});
menu($aid, $cconfirm->{id});
ok(track('Revolution 909')->{composer} eq 'Thomas Bangalter' && has_composer('Thomas Bangalter'), 'new composer created and set');

# Online album (earlier wipes removed it)
$insert->();
lms('rescan', 'onlinelibrary');
wait_scan();
($aid, @aitems) = album_menu('Discovery');
$csearch = find_item(qr/^Composer \x{2192} \x{2026} \(search/, @aitems);
$pick = find_item(qr/^Daft Punk$/, menu($aid, $csearch->{id}, 'search:daft punk'));
($cconfirm) = menu($aid, $pick->{id});
menu($aid, $cconfirm->{id});
ok(track('One More Time')->{composer} eq 'Daft Punk', 'online album composer set');
$insert->('--refresh');
lms('rescan', 'onlinelibrary');
wait_scan();
ok(track('One More Time')->{composer} eq 'Daft Punk', 'online album composer re-applied after a Spotty refresh');

lms('wipecache');
wait_scan();
ok(track('I Wanna Be Sedated')->{composer} eq 'Dee Dee Ramone' && track('Taxman')->{composer} eq 'Lennon-McCartney'
	&& track('Revolution 909')->{composer} eq 'Thomas Bangalter', 'composer overrides survive clear library & rescan');
ok(!has_composer('DeeDee Ramone') && !has_composer('George Harrison'), 'old composers still gone after rescan');

($aid, @aitems) = album_menu('Revolver');
my $cremove = find_item(qr/^Remove override: composer/, @aitems);
ok($cremove && $cremove->{name} eq 'Remove override: composer (back to George Harrison, John Lennon)', 'album menu offers to remove the composer override');
($cdone) = menu($aid, $cremove->{id});
ok($cdone && $cdone->{name} =~ /^Override removed: "Revolver" has composer George Harrison, John Lennon again/, 'composer removal reports success');
ok(track('Taxman')->{composer} eq 'George Harrison' && track('Eleanor Rigby')->{composer} eq 'John Lennon' && !track('Guest Track')->{composer}, 'original composers back, track without one has none');

print "== album override: genre\n";
sub genres { [ sort map { $_->{genre} } @{ lms('genres', 0, 100)->{genres_loop} || [] } ] }
sub has_genre { my $n = shift; scalar grep { $_ eq $n } @{ genres() } }
sub genre_id { my $n = shift; my ($g) = grep { $_->{genre} eq $n } @{ lms('genres', 0, 100)->{genres_loop} || [] }; $g && $g->{id} }

ok(has_genre('Rock & Roll') && has_genre('Rock and Roll'), 'starting point: "Rock & Roll" and "Rock and Roll" are separate genres');
($aid, @aitems) = album_menu('Revolver');
my $gsugg = find_item(qr/^Genre \x{2192} Rock and Roll$/, @aitems);
ok($gsugg, '"Rock and Roll" suggested for "Rock & Roll"');
my ($gconfirm, $gdone) = confirm_and_do($aid, $gsugg);
ok($gconfirm && $gconfirm->{name} eq 'Set genre of "Revolver" to Rock and Roll', 'genre confirm names album and genre');
ok($gdone && $gdone->{name} =~ /^Override added: every track of "Revolver" now has genre Rock and Roll/, 'genre override reports success');
ok(track('Taxman')->{genre} eq 'Rock and Roll', 'track genre replaced');
ok(!has_genre('Rock & Roll'), 'emptied genre "Rock & Roll" gone from genres');

($aid, @aitems) = album_menu('Homework');
my $gsearch = find_item(qr/^Genre \x{2192} \x{2026} \(search/, @aitems);
my @gresults = menu($aid, $gsearch->{id}, 'search:electr');
ok(find_item(qr/^Electronic \(1 tracks\)$/, @gresults), 'genre search lists matching genres with track counts');
my $newg = find_item(qr/^New genre "French House"$/, menu($aid, $gsearch->{id}, 'search:French House'));
ok($newg, 'typing an unknown genre offers "New genre"');
($gconfirm) = menu($aid, $newg->{id});
menu($aid, $gconfirm->{id});
ok(track('Revolution 909')->{genre} eq 'French House' && !has_genre('Electronica'), 'new genre created and set');

lms('wipecache');
wait_scan();
ok(track('Taxman')->{genre} eq 'Rock and Roll' && track('Revolution 909')->{genre} eq 'French House', 'album genre overrides survive clear library & rescan');
ok(!has_genre('Rock & Roll') && !has_genre('Electronica'), 'replaced genres still gone after rescan');

($aid, @aitems) = album_menu('Homework');
my $gremove = find_item(qr/^Remove override: genre/, @aitems);
ok($gremove && $gremove->{name} eq 'Remove override: genre (back to Electronica)', 'album menu offers to remove the genre override');
($gdone) = menu($aid, $gremove->{id});
ok($gdone && $gdone->{name} =~ /^Override removed: "Homework" has genre Electronica again/, 'genre removal reports success');
ok(track('Revolution 909')->{genre} eq 'Electronica' && has_genre('Electronica') && !has_genre('French House'), 'original genre back, new one gone');

print "== genre override: merge and rename\n";
sub gmenu {
	my ($genreId, $itemId, @extra) = @_;
	return @{ lms('genreinfo', 'items', 0, 100, "genre_id:$genreId", ($itemId ? "item_id:$itemId" : ()), @extra)->{loop_loop} || [] };
}
sub genre_menu {
	my $id = genre_id(shift) or return;
	my $top = find_item(qr/^Library overrides/, gmenu($id)) or return;
	return ($id, gmenu($id, $top->{id}));
}

my ($gid, @gitems) = genre_menu('Punk');
ok($gid && find_item(qr/^Rename \(type/, @gitems), 'genre menu has "Library overrides…" with Rename');
my $gms = find_item(qr/^Merge into \x{2026} \(search for a genre\)$/, @gitems);
my $gto = find_item(qr/^Punk Rock \(1 tracks\)$/, gmenu($gid, $gms->{id}, 'search:punk'));
ok($gto, 'genre merge search finds "Punk Rock"');
my ($gmconfirm) = gmenu($gid, $gto->{id});
ok($gmconfirm && $gmconfirm->{name} eq 'Merge genre Punk into Punk Rock (3 tracks)', 'genre merge confirm names both genres and the track count');
my ($gmdone) = gmenu($gid, $gmconfirm->{id});
ok($gmdone && $gmdone->{name} =~ /^Override added: genre Punk is merged into Punk Rock \(3 tracks\)/, 'genre merge reports success');
ok(!has_genre('Punk') && track('Guest Song')->{genre} eq 'Punk Rock' && track('Rockaway Beach')->{genre} eq 'Punk Rock', 'every "Punk" track is now "Punk Rock"');

($gid, @gitems) = genre_menu('Soundtrack');
my $grename = find_item(qr/^Rename \(type/, @gitems);
my ($grconfirm) = gmenu($gid, $grename->{id}, 'search:Soundtracks');
ok($grconfirm && $grconfirm->{name} eq 'Rename "Soundtrack" to "Soundtracks"', 'genre rename confirm');
my ($grdone) = gmenu($gid, $grconfirm->{id}, 'search:Soundtracks');
ok($grdone && $grdone->{name} =~ /^Override added: genre "Soundtrack" is now called "Soundtracks"/, 'genre rename reports success');
ok(has_genre('Soundtracks') && !has_genre('Soundtrack'), 'genre renamed');
($gid, @gitems) = genre_menu('Electronica');
($grconfirm) = gmenu($gid, find_item(qr/^Rename \(type/, @gitems)->{id}, 'search:electronic');
ok($grconfirm && $grconfirm->{name} eq 'Merge genre Electronica into Electronic (1 tracks)', 'renaming to an existing genre (any case) offers a merge');

lms('wipecache');
wait_scan();
ok(!has_genre('Punk') && track('Guest Song')->{genre} eq 'Punk Rock', 'genre merge survives clear library & rescan');
ok(has_genre('Soundtracks') && !has_genre('Soundtrack'), 'genre rename survives clear library & rescan');

my $settings2 = $http->get("http://localhost:$port/plugins/LibraryOverrides/settings/basic.html");
ok($settings2->{content} =~ /Genre overrides/ && $settings2->{content} =~ /Merged into Punk Rock/ && $settings2->{content} =~ /Renamed to Soundtracks/, 'settings page lists the genre overrides');
ok($settings2->{content} =~ /Composer: DeeDee Ramone \x{2192} Dee Dee Ramone/ || index($settings2->{content}, "Composer: DeeDee Ramone \xe2\x86\x92 Dee Dee Ramone") >= 0, 'settings page lists the composer override');
ok(index($settings2->{content}, "Genre: Rock &amp; Roll \xe2\x86\x92 Rock and Roll") >= 0, 'settings page lists the album genre override');

($gid, @gitems) = genre_menu('Punk Rock');
my $gmremove = find_item(qr/^Remove override: Punk merged into this genre$/, @gitems);
ok($gmremove, 'target genre menu offers to remove the merge');
($gmdone) = gmenu($gid, $gmremove->{id});
ok($gmdone && $gmdone->{name} =~ /^Override removed: Punk is a separate genre again/, 'genre merge removal reports success');
ok(has_genre('Punk') && track('Guest Song')->{genre} eq 'Punk' && track('Pinhead')->{genre} eq 'Punk Rock', 'tracks back in "Punk", "Punk Rock" keeps its own');

# Remove from the settings page
my @sform = ($settings2->{content} =~ /name="(genreKey\d+)" value="([0-9a-f]+)"/g);
my %sform = (saveSettings => 1);
while (my ($k, $v) = splice @sform, 0, 2) { $sform{$k} = $v; (my $r = $k) =~ s/genreKey/removeGenre/; $sform{$r} = 1; }
$http->post_form("http://localhost:$port/plugins/LibraryOverrides/settings/basic.html", \%sform);
ok(has_genre('Soundtrack') && !has_genre('Soundtracks'), 'genre rename removed from the settings page');

print "== the app (Material) sees genre overrides\n";
{
	my $id = genre_id('Electronic');
	my @top = @{ lms('genreinfo', 'items', 0, 100, "genre_id:$id", 'menu:1', 'html:1')->{item_loop} || [] };
	my @sub = jive_go(jive_find(qr/^Library overrides/, @top));
	ok(scalar(@sub) > 1, 'app: genre "Library overrides…" opens (got ' . scalar(@sub) . ' items)');
	my ($confirm) = jive_go(jive_find(qr/^Rename \(type/, @sub), 'Electronic Music');
	ok($confirm && $confirm->{text} eq 'Rename "Electronic" to "Electronic Music"', 'app: genre rename confirm shown');
	my ($result) = jive_go($confirm);
	ok($result && ($result->{text} // '') =~ /is now called "Electronic Music"/, 'app: genre rename result shown');
	ok(has_genre('Electronic Music'), 'app: genre renamed');
	@top = @{ lms('genreinfo', 'items', 0, 100, "genre_id:$id", 'menu:1', 'html:1')->{item_loop} || [] };
	@sub = jive_go(jive_find(qr/^Library overrides/, @top));
	($result) = jive_go(jive_find(qr/^Remove override: renamed/, @sub));
	ok($result && ($result->{text} // '') =~ /called "Electronic" again/, 'app: genre undo message shown');
	ok(has_genre('Electronic'), 'app: genre rename undone');
}

print "== work override: composer\n";
sub works_list { join('; ', sort map { "$_->{work} by $_->{composer}" } @{ lms('works', 0, 100)->{works_loop} || [] }) }

ok(works_list() =~ /Symphony No\. 5 by Beethoven/ && works_list() =~ /Symphony No\. 5 by Ludwig van Beethoven/,
	'starting point: "Symphony No. 5" is two works, one per spelling (got: ' . works_list() . ')');
($aid, @aitems) = album_menu('Symphonies');
my $wmenu = find_item(qr/^Composer of "Symphony No\. 5" \(Beethoven\)\x{2026}$/, @aitems);
ok($wmenu && find_item(qr/^Composer of "Eine kleine Nachtmusik" \(Mozart\)/, @aitems), 'album menu has one "Composer of" submenu per work');
ok(!find_item(qr/^Composer \x{2192}|^Composer of the other tracks/, @aitems), 'no album-level composer items when every track is in a work');
my @witems = menu($aid, $wmenu->{id});
my $wsearch = find_item(qr/^Composer \x{2192} \x{2026} \(search/, @witems);
my $wpick = find_item(qr/^Ludwig van Beethoven$/, menu($aid, $wsearch->{id}, 'search:beethoven'));
ok($wpick, 'work composer search finds "Ludwig van Beethoven"');
my ($wconfirm) = menu($aid, $wpick->{id});
ok($wconfirm && $wconfirm->{name} eq 'Set composer of "Symphony No. 5" to Ludwig van Beethoven, on every album with this work', 'work confirm says it applies to every album');
my ($wdone) = menu($aid, $wconfirm->{id});
ok($wdone && $wdone->{name} =~ /^Override added: "Symphony No\. 5" now has composer Ludwig van Beethoven, on every album/, 'work override reports success');
ok(track('Allegro con brio')->{composer} eq 'Ludwig van Beethoven' && track('Andante con moto')->{composer} eq 'Ludwig van Beethoven', "the work's tracks have the new composer");
ok(track('Romanze')->{composer} eq 'Mozart', 'another work on the same album is untouched');
ok(works_list() !~ /by Beethoven;|by Beethoven$/ && works_list() =~ /Symphony No\. 5 by Ludwig van Beethoven/, 'one "Symphony No. 5" by Ludwig van Beethoven (got: ' . works_list() . ')');
ok(!has_composer('Beethoven'), '"Beethoven" gone from composers');

# Album composer override on an album with works: only the tracks outside works
($aid, @aitems) = album_menu('Live');
my $other = find_item(qr/^Composer of the other tracks\x{2026}$/, @aitems);
ok($other && find_item(qr/^Composer of "Symphony No\. 5" \(Ludwig van Beethoven\)/, @aitems), 'mixed album: a work submenu and "Composer of the other tracks…"');
my $osearch = find_item(qr/^Composer \x{2192} \x{2026} \(search/, menu($aid, $other->{id}));
my $onew = find_item(qr/^New composer "Anonymous"$/, menu($aid, $osearch->{id}, 'search:Anonymous'));
($cconfirm) = menu($aid, $onew->{id});
menu($aid, $cconfirm->{id});
ok(track('Encore')->{composer} eq 'Anonymous', 'album composer override sets the track outside works');
ok(track('Allegro')->{composer} eq 'Ludwig van Beethoven', 'album composer override leaves the work track alone');

lms('wipecache');
wait_scan();
ok(track('Allegro con brio')->{composer} eq 'Ludwig van Beethoven' && track('Encore')->{composer} eq 'Anonymous', 'work and album composer overrides survive clear library & rescan');
ok(works_list() !~ /by Beethoven;|by Beethoven$/, 'still one "Symphony No. 5" after rescan (got: ' . works_list() . ')');
my $settings3 = $http->get("http://localhost:$port/plugins/LibraryOverrides/settings/basic.html");
ok($settings3->{content} =~ /Work overrides/ && index($settings3->{content}, "Composer: Beethoven \xe2\x86\x92 Ludwig van Beethoven") >= 0, 'settings page lists the work override');

($aid, @aitems) = album_menu('Symphonies');
$wmenu = find_item(qr/^Composer of "Symphony No\. 5" \(Ludwig van Beethoven\)/, @aitems);
my $wremove = find_item(qr/^Remove override: composer/, menu($aid, $wmenu->{id}));
ok($wremove && $wremove->{name} eq 'Remove override: composer (back to Beethoven)', 'work submenu offers to remove the override');
($wdone) = menu($aid, $wremove->{id});
ok($wdone && $wdone->{name} =~ /^Override removed: "Symphony No\. 5" has composer Beethoven again/, 'work override removal reports success');
ok(track('Allegro con brio')->{composer} eq 'Beethoven' && track('Allegro')->{composer} eq 'Ludwig van Beethoven', 'each album has its own composer again');
ok(works_list() =~ /Symphony No\. 5 by Beethoven/ && works_list() =~ /Symphony No\. 5 by Ludwig van Beethoven/, 'two works again (got: ' . works_list() . ')');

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
