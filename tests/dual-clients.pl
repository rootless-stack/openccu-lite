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

sub launch {
    my ($service) = @_;
    my $pid = fork() // die $!;
    return $pid if $pid;
    exec "./compose-start.sh", "/usr/libexec/openccu-lite/run-$service.sh" or die $!;
}

sub await_file {
    my ($path) = @_;
    for (1..30) {
        return if -e $path;
        sleep 1;
    }
    die "timed out waiting for $path";
}

sub stop_service {
    my ($pid) = @_;
    kill 'TERM', $pid;
    waitpid($pid, 0);
}

{
    alarm 100;
    my $run = "/run/occulite/radio";
    my $ready = "/run/occulite/compose-ready";
    my $planner = launch("radio-init");
    await_file($ready);
    die "missing fallback plan" unless -s "$run/plan.json" && -e "$run/bmcond.pending";
    die "radio released without identity" if -e "$run/bmcond.enabled" || -s "/etc/config/ids";
    my $ui = launch("occulited");
    system("curl", "-fsS", "--retry", "5", "--retry-connrefused", "--retry-delay", "1",
           "-o", "/dev/null", "http://127.0.0.1:8183/api/meta/v1/version") == 0 or die "UI unavailable";
    for my $service (qw(rfd hmipserver)) {
        my $client = launch($service);
        await_file("/tmp/radio/waiting");
        system("./radio-health.sh", $service) == 0 or die "$service not parked";
        die "$service claimed a port" if -e "/tmp/radio/helper.pid";
        stop_service($client);
        unlink "/tmp/radio/waiting";
    }
    print "UI ready with both radio daemons parked\n";

    my $server = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0, Listen => 1) or die $!;
    local $ENV{BMCOND_ARGS} = "-N 127.0.0.1:" . $server->sockport;
    my $sim = fork() // die $!;
    if (!$sim) { module($server); exit 0 }
    close $server;
    my $backend = launch("bmcond");
    delete $ENV{BMCOND_ARGS};
    await_file("$run/bmcond.enabled");
    for (1..5) {
        last unless -e "$run/bmcond.pending";
        sleep 1;
    }
    die "planner did not recover" if -e "$run/bmcond.pending";
    system("curl", "-fsS", "-o", "/dev/null", "http://127.0.0.1:8183/api/meta/v1/version") == 0
        or die "UI down after recovery";
    stop_service($ui);
    stop_service($planner);

    # A full restart with a different saved module must wait for consent.
    my $pin = "/usr/local/var/lib/occulite/hmip-module.json";
    system("mkdir", "-p", "/usr/local/var/lib/occulite") == 0 or die;
    open my $fh, ">", $pin or die $!;
    print $fh '{"sgtin":"3014F711A000040000000A03"}';
    close $fh;
    die "stale readiness" if -e $ready;
    $planner = launch("radio-init");
    await_file($ready);
    system("grep", "-q", "awaiting confirmation", "$run/bmcond.pending") == 0 or die "exchange not blocked";
    system("grep", "-q", "00000A03", $pin) == 0 or die "pin overwritten";
    die "unapproved release" if -e "$run/bmcond.enabled";
    stop_service($planner);
    local $ENV{BMCOND_ACCEPT_SGTIN} = "3014F711A000040000000A02";
    $planner = launch("radio-init");
    await_file($ready);
    die "exchange approval ignored" unless -e "$run/bmcond.enabled";
    stop_service($planner);
    stop_service($backend);
    alarm 0;
    waitpid($sim, 0);
    die "radio simulator failed" if $?;
    for my $name (qw(mmd_bidcos mmd_hmip)) {
        unlink "/var/bmcond/$name.sock" if -S "/var/bmcond/$name.sock";
    }
    print "late hardware recovered and replacement approval verified\n";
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
    # Exercise the wait-to-active transition with the same supervisor PID.
    my $pending = "/run/occulite/radio/bmcond.pending";
    system("touch", $pending) == 0 or die $!;
    my $pid = fork();
    defined $pid or die "fork: $!";
    if (!$pid) {
        exec "./run-$service.sh" or die "exec: $!";
    }
    await_file("/tmp/radio/waiting");
    die "$service claimed a port early" if -l "/tmp/radio/$name";
    unlink $pending or die $!;
    # Reproduce the original six-second outage before HMIPServer starts.
    sleep 6 if $service eq "hmipserver" && $restart++;
    my $port = listener($path);
    system("./radio-health.sh", "bmcond") == 0 or die "$name listener not ready";
    my $marker = "/tmp/radio/$name.connected";
    my $client;
    my $deadline = time() + 40;
    while (time() < $deadline) {
        my $left = $deadline - time();
        last if $left <= 0 || !IO::Select->new($port)->can_read($left);
        my $conn = $port->accept or die "accept: $!";
        die "$service missing local PTY" unless -c "/tmp/radio/$name";
        $left = $deadline - time();
        if ($left > 0 && IO::Select->new($conn)->can_read($left)) {
            my $n = sysread($conn, my $buf, 1);
            if (defined $n && $n > 0) {
                $client = $conn;
                last;
            }
        }
        # Ignore a transient open/close probe (e.g. RXTX serial port scan).
        close $conn;
    }
    die "$service did not open $name" unless $client;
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
