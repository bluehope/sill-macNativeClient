# Negotiate native Mac extension traffic independently

The native Mac viewer can receive an unsolicited drag offer when it has explicitly
enabled both ordinary files and native drag in the hello. Earlier viewers can still
copy files. A host that already accepts drag requests can process them without
sending an unsolicited offer. The server tracks consent on each connection.
The viewer checks the latest catalog on its transport queue. Requests for text
patches and secondary streams remain the opt-in for older native builds.

The standalone protocol checks compile without a Swift package name. Use the
same access level as the other shared wire types. Run
`Tests/checks/run-all.sh compatibility protocol lock-policy` and
`swift test --filter MacViewerTests` with SILL_VIEWER_TEST_HOST pointing to a
freshly built SillHost. MacNegotiationTests covers the ten existing extension
numbers, the four color choices, the ordinary file fallback and progress replies.
The lock-policy check covers both a queued offer and the list sent while locked.

A paired two-Mac trial exercised the quality controls, HEVC 4:2:0 at 5K,
a second 4K display, refresh, occlusion, fitting and removal. It used synthetic
scrolling content and a controlled window visibility flag. The experiment does
not establish performance on a third display or Finder drag behavior. The later
standalone access fix and lock gate have separate local tests.
