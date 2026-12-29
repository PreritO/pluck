# Pluck

Pull things out of your laptop screen and stand them in your room.

[![A phone pulls a chair out of a laptop screen and stands it on the floor](docs/pull.gif)](docs/pluck.mp4)

*This is a [rendered film](docs/pluck.mp4) (with sound), not phone footage. It uses the app's own models, page effects and pull rules.*

Hold your thumb on something on your Mac's screen, through your iPhone, and pull the phone back. It stretches,
pops free, and lands on your floor at its real size, leaving an empty shape on the laptop. Drag it back and
it's a picture again.

Four things come built in. Add your own by dropping a photo on the page: Claude looks at it and builds it in 3D.

## Try it

You need a Mac with macOS 15 and Xcode, an iPhone with iOS 18, and an Apple ID (a free one works).

1. `brew install xcodegen`
2. In Xcode, open Settings > Accounts and sign in with your Apple ID.
3. Run `bin/mac`. The Mac app opens and shows a code.
4. Plug in your iPhone, turn on Settings > Privacy & Security > Developer Mode, and run `bin/phone`. The first
   time, also trust yourself on the phone in Settings > General > VPN & Device Management.
5. Point the phone at the code, then hold your thumb on the chair and pull back.

Good light helps, and so does a floor with some texture. With a free Apple ID the app stops opening after 7
days; run `bin/phone` again.

## Your own photos

This part is optional and needs [Claude Code](https://claude.com/claude-code), signed in on your Mac.

- **The photo is sent to Anthropic, and each one uses your own Claude plan.** Pluck asks before the first one.
- It takes a few minutes, one photo at a time.
- One clear, solid object works best: furniture, lamps, gadgets. Plants, people and fabric come out toy-like.
- Sizes are Claude's estimate, which is why the page says "about". Measure before you buy a sofa.

To use another model: `defaults write com.<you>.pluck.mac model claude-sonnet-5-6`

## How it works

```
photo ──> Claude ──> parts, in metres ──> Mac page ──encrypted Wi-Fi──> iPhone (ARKit)
             ^             │
             └── compares ─┘
```

- **Finding the laptop.** The Mac sends the phone a picture of its page and the page's real size. ARKit looks for
  that picture, which tells the phone exactly where the screen is.
- **Building from a photo.** Claude returns about 15 to 70 simple parts with real sizes, as data, never code. The
  Mac draws them beside the photo and asks Claude what looks wrong, then uses the corrected version.
- **The pull.** `Core/Sources/PluckCore/Stage.swift` holds every rule for gripping, carrying and landing. It has no
  camera or screen code, so the tests can run it.

## Privacy

- There is no Pluck server, account or tracking.
- The camera picture never leaves the phone.
- Your page goes straight from Mac to iPhone, encrypted with a key that exists only in the code on the screen. The
  key lasts until you quit the Mac app, so don't show the code on a stream while it's open.
- The phone keeps a log of its last five sessions: movement, and the names of what you pulled out. It stays on the
  phone unless you copy it.

## Working on it

| | |
|---|---|
| `bin/check` | tests and both builds |
| `bin/demo` | the whole trick, with the real Mac app and a scripted phone in the simulator |
| `bin/film` | renders the film, picture and sound |
| `bin/pull-logs` | what happened in the last phone session |

`bin/demo` and `bin/film` also need `ffmpeg`, and `bin/film` needs Python with `numpy`. The simulator has no ARKit,
so finding the laptop and the floor can only be tried on a real iPhone.

Your app id comes from your Mac user name. To choose another, or a signing team, put `PLUCK_ID=com.you.pluck` and
`PLUCK_TEAM=XXXXXXXXXX` in a file called `.pluck`.

## Known limits

- Furniture hides things only on iPhones with LiDAR. People hide things on all recent ones.
- Some external displays and TVs report the wrong size, which makes everything the wrong size too.
- It works on Pluck's own page, not on any website.

## Thanks

The idea of letting the model see its own render beside the photo comes from
[img2threejs](https://github.com/img2threejs/img2threejs). No code from it is used here.

[MIT licence](LICENSE)
