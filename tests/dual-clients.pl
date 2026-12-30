# The real serial clients share this test container's /tmp, so run one at a time.
use strict;
use warnings;
use IO::Socket::UNIX;
use IO::Select;
use POSIX qw(WNOHANG);

# Exercise the real concentrator, Unix sockets and planner together. Only the
# physical DualCoPro module (on bmcond's loopback TCP transport) is simulated.
use IO::Socket::INET;

sub reply {
    my ($dst, $cnt, $payload) = @_;
    my $frame = pack("nCC", length($payload) + 2, $dst, $cnt) . $payload;
    my $crc = 0xd77f;
    for my $b (unpack("C*", "\xfd" . $frame)) {
        $crc ^= $b << 8;
        for (1..8) {
            $crc = (($crc << 1) ^ ($crc & 0x8000 ? 0x8005 : 0)) & 0xffff;
        }
    }
    $frame .= pack("n", $crc);
    $frame =~ s/([\xfc\xfd])/"\xfc" . chr(ord($1) ^ 0x80)/ge;
    return "\xfd" . $frame;
}

sub module {
    my ($server) = @_;
    my $radio = $server->accept or die "accept: $!";
    my %answers = (
        "0/0"   => "\x04\x02DualCoPro_App",
        "254/1" => "\x05\x01DualCoPro_App",
        "254/4" => "\x05\x01" . pack("H*", "3014F711A000040000000A02"),
        "1/2"   => pack("C*", 4,1,4,4,22,1,0,0,1,0,0),
        "1/3"   => "\x04\x01\x00",
        "1/9"   => "\x04\x01\x03",
        "2/1"   => "\x06\x01\x3f\x0a\x15",
        "2/10"  => "\x06\x01" . ("\0" x 4),
        "3/2"   => "\x01\x01\0\0",
        "3/7"   => "\x01\x01PEQ0000001",
        "3/8"   => "\x01\x01\x1e\x0a\x02",
    );
    my $frame = "";
    while (sysread($radio, my $b, 1)) {
        if ($b eq "\xfd") { $frame = ""; next }
        if ($b eq "\xfc") {
            sysread($radio, $b, 1) or die "incomplete escape";
            $b = chr(ord($b) ^ 0x80);
        }
        $frame .= $b;
        next if length($frame) < 2 || length($frame) < 4 + unpack("n", $frame);
        my (undef, $dst, $cnt, $cmd) = unpack("nCCC", $frame);
        my $data = $answers{"$dst/$cmd"} // die "unexpected module command $dst/$cmd";
        print $radio reply($dst, $cnt, $data) or die "reply: $!";
    }
}

{
    my $server = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0, Listen => 1) or die $!;
    local $ENV{BMCOND_ARGS} = "-N 127.0.0.1:" . $server->sockport;
    my $sim = fork() // die $!;
    if (!$sim) { module($server); exit 0 }
    close $server;
    my $backend = fork() // die $!;
    if (!$backend) {
        # Docker Engine may start the planner first after a reboot.
        sleep 1;
        exec "./compose-start.sh", "/usr/libexec/openccu-lite/run-bmcond.sh" or die $!;
    }
    delete $ENV{BMCOND_ARGS};
    for (1..2) {
        system("timeout", "25", "./run-radio-init.sh") == 0 or die "radio-init failed: $?";
    }
    kill 'TERM', $backend;
    waitpid($backend, 0);
    waitpid($sim, 0);
    die "radio simulator failed" if $?;
    for my $name (qw(mmd_bidcos mmd_hmip)) {
        unlink "/var/bmcond/$name.sock" if -S "/var/bmcond/$name.sock";
    }
    print "bmcond identity probed twice before client startup\n";
}

sub listener {
    my ($path) = @_;
    return IO::Socket::UNIX->new(
        Local => $path, Type => SOCK_STREAM, Listen => 1
    ) || die "$path: $!";
}

# The real backend checks both paths before opening the radio. A stale
# BidCoS socket may be removed, but a live HmIP listener must survive.
{
    local $ENV{BMCOND_ARGS} = "-t /dev/absent-radio";
    my $stale = "/var/bmcond/mmd_bidcos.sock";
    my $live = "/var/bmcond/mmd_hmip.sock";
    my $old = listener($stale);
    close $old;
    die "expected a stale socket" unless -S $stale;
    my $owner = listener($live);
    my $inode = (stat $live)[1];
    system("timeout", "5", "./run-bmcond.sh") == 256 or die "expected socket conflict";
    die "stale socket survived" if -e $stale;
    die "live socket replaced" unless -S $live && (stat $live)[1] == $inode;
    close $owner;
    unlink $live or die "$live: $!";
}

# Publish only the service's own port. The other may be late or absent.
# Relaunch HMIPServer after its first session fails, as the runtime does.
my $restart = 0;
for my $service (qw(rfd hmipserver hmipserver)) {
    my $name = $service eq "rfd" ? "mmd_bidcos" : "mmd_hmip";
    my $path = "/var/bmcond/$name.sock";
    my $pid = fork();
    defined $pid or die "fork: $!";
    if (!$pid) {
        exec "./run-$service.sh" or die "exec: $!";
    }
    # Reproduce the original six-second outage before HMIPServer starts.
    sleep 6 if $service eq "hmipserver" && $restart++;
    my $port = listener($path);
    system("./radio-health.sh", "bmcond") == 0 or die "$name listener not ready";
    die "$service did not open $name" unless IO::Select->new($port)->can_read(40);
    my $client = $port->accept or die "accept: $!";
    die "$service missing local PTY" unless -c "/tmp/radio/$name";
    my $marker = "/tmp/radio/$name.connected";
    for (1..100) {
        last if -s $marker;
        select undef, undef, undef, 0.01;
    }
    die "$service missing session marker" unless -s $marker;
    # Drop the established session, just as a bmcond process restart would.
    close $client;
    my $exited;
    for (1..150) {
        if (waitpid($pid, WNOHANG) == $pid) {
            $exited = $?;
            last;
        }
        select undef, undef, undef, 0.1;
    }
    die "$service supervisor did not fail after disconnect"
        unless defined $exited && $exited == 256;
    die "$service left a PTY behind" if -l "/tmp/radio/$name";
    die "$service left a session marker" if -e $marker;
    close $port;
    die "expected a stale socket" unless -S $path;
    system("./radio-health.sh", "bmcond") == 256 or die "stale socket reported healthy";
    unlink $path or die "$path: $!";
    print "$service attached and failed closed on EOF\n";
}
