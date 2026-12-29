# Pluck

Pull things out of your laptop screen and stand them in your room.

[![A phone pulls a chair out of a laptop screen and stands it on the floor](docs/pull.gif)](docs/pluck.mp4)

*This is a [rendered film](docs/pluck.mp4) (with sound), not phone footage. It uses the app's own models, page effects and pull rules.*

Hold your thumb on something on a screen, through your iPhone, and pull the phone back. It stretches,
pops free, and lands on your floor or table at its real size, leaving an empty shape behind. Drag it back and
it's a picture again.

- **Just the phone.** Point it at any screen, on any computer: a shop, a photo, a video. The phone cuts out what's under
  your thumb, reads the size off the page if there is one, and puffs it up into 3D as you pull.
- **With the Mac app, the real thing.** Claude rebuilds what you pulled out as a proper 3D object, all the way round. A
  rough one takes its place after 12 to 30 seconds. With Blender installed, a detailed one follows after one to three
  minutes: real wood grain, drawers, hinges and a finished back.
- **The furniture page.** 36 pieces come built in, from sofas to a scooter. Swipe across the screen for more.
- **Your photos.** Drop one on the page and Claude builds that too.

Once something is standing, drag it to move it, or drag the ring around it to turn it. Without the Mac app, pinch to
change its size.

## Try it

It isn't in the App Store yet, so you need a Mac with macOS 15 and Xcode to put it on your iPhone (iOS 18), and an Apple
ID (a free one works).

1. `brew install xcodegen`
2. In Xcode, open Settings > Accounts and sign in with your Apple ID.
3. Plug in your iPhone, turn on Settings > Privacy & Security > Developer Mode, and run `bin/phone`. The first
   time, also trust yourself on the phone in Settings > General > VPN & Device Management.
4. Point the phone at a picture on any screen, hold your thumb on it, and pull back when it buzzes.
5. For the Mac app, run `bin/mac` and point the phone at the code it shows.
6. Optional: `bin/fast3d` gives things from your Mac's screen a proper 3D shape about a second after you grab them,
   while Claude works. It needs `brew install uv` and downloads about 2 GB.
7. Optional, and worth it: `bin/workshop` installs Blender (about 300 MB, also with `uv`) for Claude to build in. Without it
   you get simpler models.

Good light helps, and so does a floor with some texture. With a free Apple ID the app stops opening after 7
days; run `bin/phone` again.

## Out of any app

Turn on "Pull Things Out of Any App" in the menu bar (the pinching hand). macOS asks you to allow screen recording, and
you may need to reopen Pluck after that. Then point the phone at Pluck's own page once, so it knows where the laptop
is, and switch to your browser.

While you build Pluck yourself, macOS may ask for screen recording again after each rebuild, because the app isn't
signed with a certificate.

## Building with Claude

Needed for photos and for things from other apps, not for the furniture page. It uses
[Claude Code](https://claude.com/claude-code), signed in on your Mac.

- **The picture is sent to Anthropic, and each one uses your own Claude plan.** Pluck asks before the first one.
- From another app, only the object you pulled out is sent, with a little of what's around it and any lines on the page
  that give a size. Not the rest of your screen.
- A rough version comes first (Claude Sonnet, about 15 parts). Then Claude Opus builds the detailed one in Blender, looks at
  it beside the photo and fixes what's off, up to six times. The lamp, TV stand and coffee table we tried took 2.5 to 4.5
  minutes in all, one thing at a time. That uses a good deal more of your plan than the rough one.
- Without Blender, Claude Opus builds a simpler one from basic shapes instead, then corrects it once.
- One clear, solid object works best: furniture, lamps, gadgets. Plants, people and fabric come out toy-like.
- The size on the page is used when there is one, from the product's details or its title ("70.9 inch TV stand"). Otherwise
  it's an estimate, so the page says "about". Measure before you buy a sofa.

To use another model for the careful version: `defaults write com.<you>.pluck.mac model claude-sonnet-5-6`

## How it works

```
photo ──> Claude ──> Blender, locked in ──> Mac page ──encrypted Wi-Fi──> iPhone (ARKit)
             ^              │
             └── compares ──┘
```

- **With only the phone.** Apple's Vision cuts the object out of the camera picture, on the phone. The cut-out is blown up
  like a balloon (`Puff.swift`): wide parts get deep, thin parts stay thin, and the back is the front mirrored. If the
  page gives no size, it goes by what the thing looks like or is called.
- **Finding the laptop, with the Mac app.** The Mac sends the phone a picture of its page and the page's real size. ARKit looks for
  that picture, which tells the phone exactly where the screen is.
- **Finding what's under your thumb.** The phone tells the Mac where you're pointing. The Mac cuts out the object there
  with Apple's Vision, on the Mac itself, and reads any dimensions in that window.
- **A shape in a second.** With `bin/fast3d`, the Mac runs [TripoSR](https://github.com/VAST-AI-Research/TripoSR) (MIT) on
  the cut-out, stands the shape level on its feet and lines it up with the picture. The front wears the picture. The sides
  the camera couldn't see get clean patches of the same materials. It takes 1.5 to 2.5 seconds on an M5 Pro and nothing leaves
  the Mac. Shiny things can get dents, and thin ones come out thick.
- **The rough version.** Claude returns simple parts with real sizes, as data, never code.
- **The detailed version.** Claude writes a [Blender](https://www.blender.org) script, and Pluck runs it (`workshop/`). Then it
  sees its work beside the photo, with the two outlines laid over each other, and tries again. The surfaces are baked into
  pictures, so the phone only gets points and JPEGs.
- **Keeping those scripts in.** A web page could try to talk Claude into writing something nasty. So each script runs in a macOS
  sandbox that can reach its own folder and Blender, and nothing else: none of your files, no network, no other programs.
  `workshop/check.py` tries 19 ways out, and `bin/check` runs it.
- **The pull.** `Core/Sources/PluckCore/Stage.swift` holds every rule for gripping, carrying and landing. It has no
  camera or screen code, so the tests can run it.

## Privacy

- There is no Pluck server, account or tracking.
- The camera picture never leaves the phone.
- With "any app" on, your paired phone gets a picture of your whole screen while another app is in front. It's off until
  you turn it on, and nothing is recorded.
- Your page goes straight from Mac to iPhone, encrypted with a key that exists only in the code on the screen. The
  key lasts until you quit the Mac app, so don't show the code on a stream while it's open.
- The phone keeps a log of its last five sessions: movement, and the names of what you pulled out. It stays on the
  phone unless you copy it.

## Working on it

| | |
|---|---|
| `bin/check` | tests and both builds |
| `bin/demo` | the whole trick, with the real Mac app and a scripted phone in the simulator, or the phone alone |
| `bin/film` | renders the film, picture and sound |
| `bin/pull-logs` | what happened in the last phone session |

`bin/demo` and `bin/film` also need `ffmpeg`, and `bin/film` needs Python with `numpy`. The simulator has no ARKit,
so finding the laptop and the floor can only be tried on a real iPhone.

Your app id comes from your Mac user name. To choose another, or a signing team, put `PLUCK_ID=com.you.pluck` and
`PLUCK_TEAM=XXXXXXXXXX` in a file called `.pluck`.

## Known limits

- Furniture hides things only on iPhones with LiDAR. People hide things on all recent ones.
- With only the phone, what comes out is a puffed-up picture: good from the front, a guess from the side and back. Lamps
  and vases do best, open things like chairs worst. It also carries any glare or tilt the camera saw.
- Sizes in a page's details belong to its main product, so "customers also viewed" things can come out the wrong size.
- Some external displays and TVs report the wrong size, which makes everything the wrong size too.
- From other apps, it finds one object at a time, and clear pictures work best. Video keeps changing under your thumb.
- Only the main display can be pulled from.

## Thanks

The idea of letting the model see its own render beside the photo comes from
[img2threejs](https://github.com/img2threejs/img2threejs). No code from it is used here. The detailed models are made in
[Blender](https://www.blender.org) (GPL), which Pluck runs as a separate program and doesn't include.

[MIT licence](LICENSE)
