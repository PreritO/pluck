---
name: verify
description: Prove a Pluck change works. Use before saying any code change here is done.
---
1. `bin/check`: tests and both builds.
2. Changed the phone app, the rules, the link or the look? `bin/demo` runs the real Mac app with the simulator (scripted camera and thumb). Look at `build/demo.png`, and check the printed events: gripped, plucked, placed, built, pickedUp, threw, landed.
3. Changed the Mac page or effects? `build/mac/Build/Products/Debug/PluckMac.app/Contents/MacOS/PluckMac --frames <folder>` saves five pictures. Look at them.
4. Changed shapes, the prompt or rendering? Run `pluck3d` on a real photo and look at `final.png` in the folder.
5. Then `bin/phone`, have the user try it, and read `bin/pull-logs`. The simulator proves nothing about finding the laptop, the floor, real light, or hiding.

Report what ran, what it showed, and what only a real phone can show.
