# ME 2 tests against a running HongMix (API on port 8088)

Both scripts change the session (they add colour inputs, record a few seconds) and clean up after
themselves. Back up `~/Library/Application Support/HongMix/last-session.bmix` first.

- `python3 tests/me2/api_test.py <tmpdir>`: ME 2 and the Master Overlays through the vMix-style API
  (`Mix=1`, `MasterOverlay1In`, `MasterFadeToBlack` …). Every record output is routed to ME 2 and the
  centre pixel of each recording is compared with the Program snapshot.
- `python3 tests/me2/restore_test.py <tmpdir> setup`, quit HongMix, start it again, then
  `python3 tests/me2/restore_test.py <tmpdir> check`: ME 2 and the Master Overlays survive a restart.

Needs `ffmpeg` and at least one record output.
