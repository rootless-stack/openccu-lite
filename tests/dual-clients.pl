# The real serial clients share this test container's /tmp, so run one at a time.
use strict;
use warnings;
use IO::Socket::UNIX;
use IO::Select;
use POSIX qw(WNOHANG);

my %ports;
for my $name (qw(mmd_bidcos mmd_hmip)) {
    $ports{$name} = IO::Socket::UNIX->new(
        Local => "/var/bmcond/$name.sock", Type => SOCK_STREAM, Listen => 1
    ) or die "$name: $!";
}
system("./radio-health.sh", "bmcond") == 0 or die "listeners not ready";
for my $service (qw(rfd hmipserver)) {
    my $name = $service eq "rfd" ? "mmd_bidcos" : "mmd_hmip";
    my $pid = fork();
    defined $pid or die "fork: $!";
    if (!$pid) {
        exec "./run-$service.sh" or die "exec: $!";
    }
    die "$service did not open $name" unless IO::Select->new($ports{$name})->can_read(40);
    my $client = $ports{$name}->accept or die "accept: $!";
    die "$service missing local PTY" unless -c "/tmp/radio/$name";
    # Drop the established session, just as a bmcond process restart would.
    close $client;
    for (1..150) {
        last if waitpid($pid, WNOHANG) == $pid;
        select undef, undef, undef, 0.1;
    }
    die "$service supervisor did not fail after disconnect" unless $? == 256;
    die "$service left a PTY behind" if -l "/tmp/radio/$name";
    print "$service attached and failed closed on EOF\n";
}
