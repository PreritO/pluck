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
  rough one takes its place after about 12 seconds for a lamp and 30 for a scooter, a careful one after half a minute to
  two minutes.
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
- A rough version comes first (Claude Sonnet, about 15 parts), then a careful one (Claude Opus), then one correction.
  Simple things are done in about a minute and a half, detailed ones in a few minutes, one thing at a time.
- One clear, solid object works best: furniture, lamps, gadgets. Plants, people and fabric come out toy-like.
- Sizes are Claude's estimate unless the page gives one, so the page says "about". Measure before you buy a sofa.

To use another model for the careful version: `defaults write com.<you>.pluck.mac model claude-sonnet-5-6`

## How it works

```
photo ──> Claude ──> parts, in metres ──> Mac page ──encrypted Wi-Fi──> iPhone (ARKit)
             ^             │
             └── compares ─┘
```

- **With only the phone.** Apple's Vision cuts the object out of the camera picture, on the phone. The cut-out is blown up
  like a balloon (`Puff.swift`): wide parts get deep, thin parts stay thin, and the back is the front mirrored. If the
  page gives no size, it goes by what the thing looks like or is called.
- **Finding the laptop, with the Mac app.** The Mac sends the phone a picture of its page and the page's real size. ARKit looks for
  that picture, which tells the phone exactly where the screen is.
- **Finding what's under your thumb.** The phone tells the Mac where you're pointing. The Mac cuts out the object there
  with Apple's Vision, on the Mac itself, and reads any dimensions in that window.
- **A shape in a second.** With `bin/fast3d`, the Mac runs [TripoSR](https://github.com/VAST-AI-Research/TripoSR) (MIT) on
  the cut-out, stands the shape on its feet, lines it up with the picture and wears the picture as its skin. It took 1.1
  seconds on an M5 Pro and nothing leaves the Mac. Shiny things can get dents, and thin ones come out thick.
- **Building from a photo.** Claude returns about 15 to 70 simple parts with real sizes, as data, never code. The
  Mac draws them beside the photo and asks Claude what looks wrong, then uses the corrected version.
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
- Sizes read from a page belong to its main product, so "customers also viewed" things can come out the wrong size.
- Some external displays and TVs report the wrong size, which makes everything the wrong size too.
- From other apps, it finds one object at a time, and clear pictures work best. Video keeps changing under your thumb.
- Only the main display can be pulled from.

## Thanks

The idea of letting the model see its own render beside the photo comes from
[img2threejs](https://github.com/img2threejs/img2threejs). No code from it is used here.

[MIT licence](LICENSE)
