# Upstream answers a legacy BidCos system Identify locally, even without
# physical hardware. Use the exact request and response for sequence 1.
use strict;
use warnings;
use IO::Socket::UNIX;

alarm 10;
sub connect_bidcos {
    my $socket = IO::Socket::UNIX->new(Peer => "/var/run/mmd/mmd_bidcos.sock", Type => SOCK_STREAM)
        or die "connect: $!";
    return $socket;
}
my $request = pack("H*", "fd00030001009e03");
my $response = pack("H*", "fd000e00010402436f5f4350555f417070f014");
my $first = connect_bidcos();
syswrite($first, $request, 5) == 5 or die "partial request: $!";
close $first;

my $client = connect_bidcos();
# The new session must parse a split request and two coalesced requests.
syswrite($client, $request, 4) == 4 or die "first half: $!";
select undef, undef, undef, 0.1;
my $rest = substr($request, 4) . ($request x 2);
syswrite($client, $rest) == length($rest) or die "second half: $!";
my $got = "";
while (length $got < 3 * length $response) {
    sysread($client, my $chunk, 1024) or die "short reply: $!";
    $got .= $chunk;
}
die "unexpected Identify response: " . unpack("H*", $got) unless $got eq ($response x 3);
print "multimacd reconnect, split and coalesced frames passed\n";
