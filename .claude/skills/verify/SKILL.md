---
name: verify
description: Prove a Pluck change works. Use before saying any code change here is done.
---
1. `bin/check`: tests, clip replay, both builds. "SKIPPED" on replay means there are no clips, so hand tracking is unproven. Say so.
2. Changed how something looks on the phone, or the phone-to-Mac link? Run both together:
   - Mac: `open -n build/mac/Build/Products/Debug/PluckMac.app --args --code "$CODE"` with `CODE="PLUCK1|pluck-test|$(openssl rand -base64 32)"`
   - Phone: build for an iOS 26.5 simulator, then `xcrun simctl launch <id> com.preritoberai.pluck --demo --pair "$CODE"`
   - Take phone screenshots over 8 seconds: photo pulled out, carried, thrown back, gone.
   - Leave out `--pair` to see the practice orb.
3. Changed the Mac effects? `build/mac/Build/Products/Debug/PluckMac.app/Contents/MacOS/PluckMac --frames <folder>` saves ten pictures. Look at them.
4. Changed tracking, grabbing or throwing? `bin/phone`, then have the user try it. The simulator has no camera, so it proves nothing about tracking, delay, hiding behind fingers, or finding the laptop.

Report what ran, what it showed, and what only a real phone can show.
