**Restore native Mac controls and keep transport experiments separate (2027-01-01, feature/7492-native-controls).**

Start with the 7487 dual-display tree. Reuse the existing Mac controls, pairing store, settings negotiation and transport. Do not add the subsequent queue experiments or a login-only tuning policy.

Bonjour labels are informational. The remote port must be explicit. Recents store only the endpoint, and the local pairing indicator reads no secret bytes. Forgetting an endpoint requires confirmation and does not revoke the client on the remote Mac.

The display panel and menu share the same actions. A rejected mode change falls back to the last size confirmed by decoded video for that slot. Discard that fallback on close or transport loss. If restoration is rejected, close just the affected auxiliary window. Hide advanced feedback settings on hosts that do not advertise support.

Run MacViewerTests with SILL_VIEWER_TEST_HOST pointing to a synthetic-capable local SillHost. Tests cover malformed TXT, port isolation, an offscreen panel, a rejected resize, session consent and audio across simulated lock. Verify discovery, real Keychain prompts, display allocation and input on two Macs before adopting. The local 7492 identity changes belong only in the packaging patch.
