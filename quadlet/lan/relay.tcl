# occulited and openccu-logic accept loopback binds only. Relay opaque TCP,
# including long-lived lite-rpc streams, inside the private network namespace.
proc finish {a b args} {
    catch {close $a}
    catch {close $b}
}
proc accept {target client addr port} {
    if {[catch {socket 127.0.0.1 $target} api]} {
        close $client
        return
    }
    foreach channel [list $client $api] {
        fconfigure $channel -blocking 0 -translation binary -buffering none
    }
    fcopy $client $api -command [list finish $client $api]
    fcopy $api $client -command [list finish $client $api]
}
socket -server [list accept 8183] -myaddr 0.0.0.0 18183
socket -server [list accept 8301] -myaddr 0.0.0.0 18301
vwait forever
