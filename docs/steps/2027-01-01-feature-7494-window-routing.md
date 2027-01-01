**Keep held window frames on their own surfaces while switching sources (2027-01-01)**

The Host may encode a new source before its window list reaches the receiver.
An untagged key could then reconfigure the sink for the previous source. The last
frame of a held background window would show the wrong window until reselected.

While waiting for a source change, discard untagged parameter sets and frames.
If a key was lost this way, use normal rate-limited recovery on confirmation.
Leave the last accepted frame on the previous window. Keep independently routed
background surfaces on their existing path. No wire, Host or bitrate change.

WindowRoutingTests replays an early key, a repeated list, and a second switch
with indistinguishable dimensions. Check app windows in both orders with live
background updates enabled and disabled. The replay does not cover all possible
simultaneous picks by multiple devices.
