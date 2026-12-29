---
name: verify
description: Prove a Pluck change works. Use before saying any code change here is done.
---
1. `bin/check`: tests and both builds.
2. Changed the phone app, the rules, the link or the look? `bin/demo` runs the real Mac app with the simulator (scripted camera and thumb). Look at `build/demo.png`, and check the printed events: gripped, plucked, placed, built, pickedUp, threw, landed.
3. Changed the Mac page or effects? `build/mac/Build/Products/Debug/PluckMac.app/Contents/MacOS/PluckMac --frames <folder>` saves every shelf, and the effects on the first. Look at them.
4. Changed pulling from other apps? `pluck3d --find <screenshot> <folder> <x> <y>` shows what's cut out, and `PLUCK_SCREEN=<screenshot> PLUCK_REACH=<x,y> bin/demo` runs it end to end. Seeing the real screen needs the user's screen recording permission.
5. Changed shapes, the prompt or rendering? Run `pluck3d` on a real photo and look at `final.png` in the folder. For the workshop, `pluck3d --craft` and look at the last `sheet.jpg`, then `PLUCK_THINGS=<folder of <UUID>/{photo.png,craft.bin}> bin/demo 62` to see it on the phone.
6. Then `bin/phone`, have the user try it, and read `bin/pull-logs`. The simulator proves nothing about finding the laptop, the floor, real light, or hiding.

Report what ran, what it showed, and what only a real phone can show.
