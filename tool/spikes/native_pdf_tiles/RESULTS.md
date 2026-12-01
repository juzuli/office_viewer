# Spikes (a) and (b): Android `PdfRenderer` and Apple `CGPDF` tile rendering

**Status: not run in P0 (deliberate deviation, approved 2026-11-28).**

The roadmap asks for throwaway native spikes: (a) Android `PdfRenderer` 512 px
tiles at 3 scales on API 24 and 35 emulators (latency, Pigeon `Uint8List`
transfer cost, renderer pool of 2) and (b) Apple `CGPDF` tile render on iOS
(latency, memory). They are not built now. No throwaway native code was written
and no numbers exist. Both are measured in **P4**, against the real OS render
backends once they exist, with the same go/no-go threshold (Android tile p95
under 60 ms at 2x on a mid-range device). The deviation is recorded in
`docs/deviations.md`.

One environment fact to plan for: this machine's Xcode 16.2 has no iOS platform
runtime installed ("iOS 18.2 is not installed"), so no iOS build or simulator
run is possible here until Xcode > Settings > Components installs it (a
download); see `docs/size.md`.
