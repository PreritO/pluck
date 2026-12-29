# Pluck

iPhone AR app (Swift, ARKit, RealityKit, Vision). Read PRODUCT.md first.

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

## Also
- `Mac/` is the laptop app (`bin/mac` builds and opens it). It shows the photo and a pairing QR code.
- `Core/Sources/PluckCore/Stage.swift` holds the grab, carry and throw rules. `Link.swift` beside it is the encrypted phone-to-Mac link; the key is only ever in the QR code.
- The Mac shader is compiled at launch, so no Metal toolchain download is needed.
- The phone app saves every hand reading and drawn frame (numbers, no video) to `Documents/logs`. `bin/pull-logs` fetches them and `bin/report` shows how steady the session was. Look there before changing tracking.
