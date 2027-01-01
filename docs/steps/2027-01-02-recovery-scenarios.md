# Inspect short rate dips and the final picture with existing pacing logs

From the repository root, python3 Scripts/pacing/recovery.py CASE prints a
command. Nothing starts automatically. CASE can be control, single, repeated
or quiet. To collect logs later, build the new pacing host as usual with
Scripts/pacing/build.sh --new-only and use a fresh PACING_RUNS directory per
build and repetition. Each printed command writes brief-CASE files. Keep
the source, build, machine and relay settings fixed across matched controls.
Use Python 3 with TLS 1.3 support on loopback. No device changes are required.

Read a saved run with python3 Scripts/pacing/recovery.py CASE --logs DIR.
The three moving cases target 60 fps and share 25 Mbps, 10 ms added RTT
and a 128 KiB queue. Dips start at relay seconds 3 and optionally 6, with
1 Mbps for 750 ms each. Compare the printed downlink times in the log.
They include relay sampling delay. In quiet the host stops capturing from
its own second 3.5 for six seconds. Its clock starts independently. That
case can exercise a resend during a still spell. It cannot force a specific
discard or simulate loss of a particular packet.

For each rate increase measure milliseconds until the end of the first full
device window at median age <=45 ms with video, before the next dip. This
uses the existing age threshold with a stricter window than summarize.py.
Missing recovery is null and counts in unobserved. Also withhold the maximum
if any dip is unresolved. For quiet, use final_seen and final_observation_ms
from the start of the still window to a sampled newest stamp at least as
recent as the last host frame. Lack of new frames during quiet is expected.
These are coarse receipt observations at about one-second resolution.
They do not time display, confirm pixels, or detect decoder failure.
Keep complete short logs from a single run in the same timezone. Run
python3 -B Scripts/pacing/test_recovery.py for parser checks.
