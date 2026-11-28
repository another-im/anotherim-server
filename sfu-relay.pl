#!/usr/bin/perl
# sfu-relay.pl: the group rooms' voice signalling for the host's TLS proxy
# (compose.mux.yaml's mux-sfu). The MUX box's LiveKit listens on
# 127.0.0.1:7880 inside ejabberd's network namespace, where a port published
# by the container runtime never arrives (it is forwarded to the container's
# own address). This relay, in the same namespace, listens on LISTEN_PORT
# (7890) of every address there, and carries each connection to LiveKit:
# compose publishes 127.0.0.1:7880 of the host to it, so the signalling
# stays on the host's loopback for the proxy (wss://sfu.<domain>). Bytes
# are copied as they come, both ways (a WebSocket after an HTTP upgrade);
# a connection ends when either side closes. Nothing is logged but errors.
use strict;
use warnings;
use IO::Socket::INET;
use IO::Select;
use POSIX ();

my $listen_port = $ENV{LISTEN_PORT} || 7890;
my $target = $ENV{TARGET} || '127.0.0.1:7880';
$SIG{CHLD} = sub { 1 while waitpid(-1, POSIX::WNOHANG()) > 0 };
$SIG{PIPE} = 'IGNORE';
$SIG{TERM} = $SIG{INT} = sub { POSIX::_exit(0) };
$| = 1;

my $server = IO::Socket::INET->new(LocalAddr => '0.0.0.0', LocalPort => $listen_port,
                                   Listen => 128, ReuseAddr => 1, Proto => 'tcp')
    or die "sfu-relay: cannot listen on port $listen_port: $!\n";
print "sfu-relay: port $listen_port to $target\n";

while (1) {
    my $client = $server->accept or next;
    my $pid = fork;
    if (!defined $pid) { warn "sfu-relay: fork: $!\n"; close $client; next }
    if ($pid) { close $client; next }
    close $server;
    my $up = IO::Socket::INET->new(PeerAddr => $target, Proto => 'tcp', Timeout => 10);
    if (!$up) { warn "sfu-relay: cannot reach $target: $!\n"; close $client; POSIX::_exit(0) }
    my $sel = IO::Select->new($client, $up);
    my %peer = ($client => $up, $up => $client);
    OUTER: while (1) {
        for my $from ($sel->can_read) {
            my $n = sysread($from, my $buf, 65536);
            last OUTER if !$n;
            my $to = $peer{$from};
            my $off = 0;
            while ($off < $n) {
                my $w = syswrite($to, $buf, $n - $off, $off);
                last OUTER if !defined $w;
                $off += $w;
            }
        }
    }
    close $client;
    close $up;
    POSIX::_exit(0);
}
