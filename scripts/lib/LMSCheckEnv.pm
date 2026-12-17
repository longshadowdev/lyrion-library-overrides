package LMSCheckEnv;

# Loaded with -MLMSCheckEnv (cwd = LMS checkout, or LMS_DIR set) so that
# `perl -c` on a plugin module sees the same environment as slimserver.pl:
# the main:: constants LMS code uses (main::SCANNER, main::INFOLOG, ...) and
# LMS's bundled CPAN libraries, including the XS ones for this perl/arch.

use strict;
use Cwd ();

my $lms;

BEGIN {
	$lms = $ENV{LMS_DIR} || Cwd::getcwd();
	die "LMSCheckEnv: $lms is not an LMS checkout\n" unless -f "$lms/slimserver.pl";
}

# Same @INC as Slim::bootstrap::loadModules builds, without its runtime
# checks (those need slimserver.pl's $Bin).
BEGIN {
	require Config;
	my $archname = $Config::Config{archname};
	my $version  = $Config::Config{version};
	(my $major = $version) =~ s/\.\d+$//;
	(my $arch = $archname) =~ s/^i[3456]86-/i386-/;
	$arch =~ s/gnu-//;

	unshift @INC, (
		"$lms/CPAN/arch/$major/$arch",
		"$lms/CPAN/arch/$major/$arch/auto",
		"$lms/CPAN/arch/$version/$archname",
		"$lms/CPAN/arch/$major/$archname",
		"$lms/CPAN/arch/$archname",
		"$lms/CPAN/arch/$major",
		"$lms/lib",
		"$lms/CPAN",
		$lms,
	);
}

package main;

use constant SCANNER       => 0;
use constant RESIZER       => 0;
use constant ISWINDOWS     => 0;
use constant ISMAC         => 0;
use constant TRANSCODING   => 1;
use constant PERFMON       => 0;
use constant DEBUGLOG      => 1;
use constant INFOLOG       => 1;
use constant STATISTICS    => 1;
use constant SB1SLIMP3SYNC => 1;
use constant WEBUI         => 1;
use constant NOMYSB        => 1;
use constant LOCALFILE     => 0;
use constant NOBROWSECACHE => 0;
use constant SLIM_SERVICE  => 0;
use constant NOUPNP        => 0;
use constant ISACTIVEPERL  => 0;
use constant SLIMPROTO_PORT => 3483;
sub HAS_AIO { 0 }
our $VERSION = "9.2.0";

# Some core modules (e.g. Slim::Utils::Unicode) query the OS at compile time.
BEGIN {
	require Slim::Utils::OSDetect;
	Slim::Utils::OSDetect::init();
}

1;
