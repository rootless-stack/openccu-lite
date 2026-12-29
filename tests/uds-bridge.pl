# Run inside the target Linux image. A real PTY and AF_UNIX listener suffice.
use strict;
use warnings;
use IO::Socket::UNIX;
use IO::Select;

alarm 20;
my $path = "/tmp/mmd-test.sock";
my $link = "/tmp/mmd-test";
my $server = IO::Socket::UNIX->new(Local => $path, Type => SOCK_STREAM, Listen => 1)
    or die "listen: $!";
my $pid = fork();
defined $pid or die "fork: $!";
if (!$pid) {
    exec "uds-pty-bridge", $path, $link or die "exec: $!";
}
for (1..200) {
    last if -c $link;
    select undef, undef, undef, 0.01;
}
die "premature connection" if IO::Select->new($server)->can_read(0.1);

sub send_all {
    my ($fd, $data) = @_;
    while (length $data) {
        my $n = syswrite($fd, $data) or die "write: $!";
        substr($data, 0, $n, "");
    }
}

sub expect {
    my ($fd, $data) = @_;
    my $got = "";
    while (length $got < length $data) {
        sysread($fd, my $b, 513) or die "short read: $!";
        $got .= $b;
    }
    die "data mismatch" unless $got eq $data;
}

my $data = pack("C*", 0..255) x 32;
for my $round (1..2) {
    open(my $pty, "+<", $link) or die "open: $!";
    my $sock = $server->accept or die "accept: $!";
    send_all($pty, $data);
    expect($sock, $data);
    send_all($sock, $data);
    expect($pty, $data);
    if ($round == 1) {
        # Queue more than the PTY can accept and leave it unread while an
        # independent command travels back to the socket.
        my $burst = $data x 6;
        send_all($sock, $burst);
        select undef, undef, undef, 0.1;
        send_all($pty, "upstream");
        expect($sock, "upstream");
        expect($pty, $burst);
        send_all($sock, "stale");
        select undef, undef, undef, 0.1;
        close $pty;
        die "session survived PTY close" unless sysread($sock, my $extra, 1) == 0;
    } else {
        # Stop the reader to ensure more than one block arrives with HUP.
        kill "STOP", $pid;
        send_all($sock, $data);
        close $sock;
        kill "CONT", $pid;
        expect($pty, $data);
    }
}
waitpid($pid, 0);
die "socket EOF must fail the helper" unless $? == 256;
die "stale PTY link" if -l $link;
print "PTY round trips, reopen and socket EOF passed\n";
