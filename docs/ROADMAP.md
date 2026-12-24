# Roadmap

## Priority 1: rendering stability
- Investigate blackout on fast head rotation; distinguish full environment blackout, window-only loss and passthrough loss.
- Retain the latest completed image instead of starving rendering while newer images are pending.
- Measure delivered frame intervals and compositor timing, not merely requested display refresh rate.
- Evaluate stale-pose and reprojection behavior separately; preserve lens geometry and natural scale.

## Priority 2: sustained performance
- Preserve the observed reduction in heating.
- Measure sustained frame pacing and thermal behavior, and identify expensive image copies or synchronization.
- Avoid spending GPU/CPU work on layers that are inactive.
- Never hide latency by blindly increasing refresh rate or zoom.

## Priority 3: reliable input
- Test pinch press/release lifecycle, false clicks, missed presses, edge targeting, loss/reacquisition and pointer ownership.
- Verify Bluetooth and USB OTG mouse input independently of hand input.
- Confirm the displayed cursor matches actual hit-test coordinates.

## Priority 4: delivery
- Inventory source and asset licenses before publishing.
- Import only authorized code, preserve exact baseline provenance, and configure CI against the real codebase.
- Keep release builds versioned and reproducible; record verification and physical device test results.
- Additional environments are a lower priority until rendering and input are reliable.
