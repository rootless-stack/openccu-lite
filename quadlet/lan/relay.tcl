# occulited accepts loopback binds only. Relay opaque TCP, including long-lived
# lite-rpc streams, inside the private network namespace.
proc finish {a b args} {
    catch {close $a}
    catch {close $b}
}
proc accept {client addr port} {
    if {[catch {socket 127.0.0.1 8183} api]} {
        close $client
        return
    }
    foreach channel [list $client $api] {
        fconfigure $channel -blocking 0 -translation binary -buffering none
    }
    fcopy $client $api -command [list finish $client $api]
    fcopy $api $client -command [list finish $api $client]
}
socket -server accept -myaddr 0.0.0.0 18183
vwait forever
