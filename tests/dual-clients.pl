# The real serial clients share this test container's /tmp, so run one at a time.
use strict;
use warnings;
use IO::Socket::UNIX;
use IO::Select;
use POSIX qw(WNOHANG);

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
