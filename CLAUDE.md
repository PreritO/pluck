# Pluck

iPhone AR app (Swift, ARKit, RealityKit, Vision). Read PRODUCT.md first. Only build the current step.

- `Core/` is a Swift package with all hand, pinch and motion logic. It has no ARKit or UI code, so the
  Mac replay test runs exactly what the phone runs. New tracking logic goes there, with a test.
- `App/` is the iPhone app: camera, drawing, clip recorder. `project.yml` generates the Xcode project.
- `bin/check` runs tests, clip replay and an iPhone build. `bin/phone` installs on the plugged-in
  iPhone. `bin/pull-clips` copies recorded test clips off it.
- ARKit does not run in the simulator. `--demo` runs the app there with a scripted hand, which checks
  the look only, never the tracking.
- Tune thresholds against recorded clips, not by guessing. "Feels right" is decided on a real phone.
- `clips/` and `logs/` are for private recordings. Both are gitignored; never commit or upload them.
- Ask before changing signing, entitlements or adding dependencies.
