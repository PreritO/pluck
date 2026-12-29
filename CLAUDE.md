# Pluck

iPhone AR app and Mac app (Swift, ARKit, RealityKit, SceneKit, Metal). Read PRODUCT.md first.

- `Core/` is a Swift package with everything that isn't UI or ARKit. New rules go there, with a test.
  - `Stage.swift`: grip, pull, carry, place, slide, turn, send home. `Ground.swift`: where the floor is and what lands on it. `Link.swift`: encrypted phone-to-Mac link; the key is only ever in the QR code.
  - `Model.swift`: an object as real-size parts, data only. `Mesher.swift` turns parts into triangles. `Patterns.swift` draws wood, leather and so on.
  - `Puff.swift` blows a cut-out picture up into 3D at once. `Shot.swift` places a spot in a camera picture in the room, for when there is no Mac.
  - `Shape.swift` reads the solids that `fast3d/serve.py` makes with TripoSR. `Mac/Shaper.swift` keeps that helper running while a phone is looking at the screen; `bin/fast3d` installs it. The phone shows whichever is best so far: puff, shape, Claude's model.
  - `Finder.swift` cuts out whatever is at a spot on the screen, on the phone and the Mac. `Sizes.swift` reads dimensions from a page's words.
  - `Maker.swift` (Mac): asks Claude Code (`claude -p`, the user's own sign-in) to build a model from a photo, a quick rough one beside the careful one, shows it `Studio.swift` renders beside the photo, and asks again.
- `App/` is the iPhone app. `Solid.swift` draws one object, `Session.swift` ties it all together.
- `Mac/` is the page. `Page.swift` lays it out, `Cutout.swift` lifts the object out of a photo, `PageSurface.swift` draws the effects (shader compiled at launch, so no Metal toolchain needed). `Screen.swift` watches the display when another app is in front, and covers what's being pulled. `Mac/Models/` are our own designs, listed in `catalog.json`; make more with `pluck3d --design`. Never copy a real product or brand into them.
- `Mac/Film.swift` and `bin/film` render the demo film with the real models, page and rules. `art/` makes the icons and every sound.
- `project.yml` generates the Xcode project, through `bin/generate`, which also sets the app id (override in an ignored `.pluck` file). `bin/check` tests and builds, `bin/demo` films the whole trick in the simulator (`PLUCK_SCREEN` and `PLUCK_REACH` pull from a screenshot instead; `PLUCK_LOOK` plays the phone with no Mac. Apple's cut-out doesn't run in the simulator, so the Mac does that part first), `bin/mac` opens the Mac app, `bin/phone` installs on the iPhone, `bin/pull-logs` shows what happened in the last phone session.
- `swift run -c release --package-path Core pluck3d <photo> <folder>` tries photo-to-3D from the terminal. Each run uses the user's Claude plan.
- ARKit does not run in the simulator. Finding the laptop, floor, shadows and hiding can only be judged on a real phone.
- `clips/` and `logs/` are for private recordings. Both are gitignored; never commit or upload them.
- Ask before changing signing, entitlements or adding dependencies.
