# A single remote client after a backlog drop

SILL_FAST_DRAIN=1 on the host enables a trial. A real queue drop on a solo remote stream creates a one-use request ticket. The send completion rechecks the idle budget, keyframes in flight, client identity, picture state and connection. A scheduled wake rechecks those conditions. The ticket expires on reset, successful recovery or an ordinary request. The shared request clock spaces these attempts by at least 650 ms, a value to test. Mixed connections and clients waiting for their first frame keep ordinary pacing. The existing sweep still handles a quiet source.

Run Tests/checks/remote-drain/run.sh and Tests/checks/home-pacing/run.sh. On hardware compare solo and mixed connections, pressure and drain, static last pictures, keyframe size and count, recovery gaps and total payload. Keep the feature disabled pending those results.

Also set SILL_FINAL_KEY=1 to check for an already drained queue at the discard itself. If the first recovery key is withheld by the server, allow just one more ticket subject to the same checks and spacing. A successful key clears the retry. A missing network acknowledgement or a decoder failure after a successful send is outside this experiment. No wire changes.
