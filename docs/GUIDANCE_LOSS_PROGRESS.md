# Guidance loss feedback (#92)

A loss under 300 ms is ridden out: nothing is presented, the status line is
unchanged, and if usable frames come back first, guidance resumes at once with
no recovery wait. After 300 ms, tones and haptics pause; a short voice cue
already playing can finish, and the instruction and status stay steady. The
preview may show the last verified outline on its matching image for up to
250 ms as the camera advances. If the panel is still lost after 400 ms, the app
publishes the panel-loss status and plays one loss cue, together and once per
episode. After a loss that got past the ride-out, a panel sighting starts
recovery: after 150 ms of usable frames, no more than 250 ms apart, guidance
resumes from fresh geometry and starts a new arrival hold. Isolated sightings
leave the episode open, and an unchanged spoken direction stays quiet on
recovery. A missing fingertip on usable panel tracking stays quiet without a
loss announcement; valid AR prediction and arrival use the existing guidance
calculation.

`GuidanceLossEpisode` belongs to one guidance loop. Its clock is monotonic,
with an injected clock reading for deterministic tests. No timer survives Stop
or reference replacement. The tracker must keep emitting lost frames during a
gap, as required by the shared stream contract.

The haptics logger records elapsed engine creation/start attempts in milliseconds.
This measures startup cost; it does not change the haptic implementation.

Simulator regressions cover the 300 ms ride-out, quiet feedback after it,
brief recovery, stable recovery after a longer loss, one sustained-loss
announcement, Stop/replacement, prediction,
missing fingers, and arrival. Device haptic timing still needs a phone. Merge #104 (#91) before this
PR as listed in the issue dependency.
