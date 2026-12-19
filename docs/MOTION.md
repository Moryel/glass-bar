# How the bar moves

This page is about the animations in GlassBar and how the glass reacts to your finger. It's written for people who want to read the code, change it, or make a theme and understand what the motion settings do. Everything here lives in `Sources/Glass.swift` unless another file is named.

## The one rule

Nothing on the bar moves unless something changed. A press, a panel opening, an app coming to the front. When the change is done the bar is still again.

The Touch Bar is drawn by a system process, TouchBarServer, and it redraws the whole strip for every frame of an animation, however small the part that moves. So the length of an animation matters more than how it looks. There are no endless pulses or spinners, and the lights behind the glass stop after a while too (see [Keeping it light](#keeping-it-light)).

## Fluid or standard

A theme picks `"motion": "fluid"` or `"standard"`. Fluid is what makes panels grow out of their button and one app's buttons flow into the next. Three things have to be true for it to run, and they're folded into one value, `isFluid`, that views read from the environment:

- the theme's `motion` is `fluid`
- Theme > Theme Animations is on
- Reduce Motion is off in System Settings > Accessibility

With standard motion panels still change, they just fade and sharpen in place (`focusIn`: from 92% size and a slight blur to normal). The press itself works the same either way.

All the springs are in one place, `Springs`. If you want to change how something feels, start there.

## Pressing a button

Every button on the bar gets the same modifier, `LiquidPress`. It owns the gesture and a small `PressState` object that holds what the touch is doing right now: pressed or not, where the finger is, how far it has moved, and a `glow` value from 0 to 1 that the glass uses for its light.

When your finger lands:

1. The button grows on a quick spring with a little overshoot (`Springs.press`, response 0.3, damping 0.58). About 10% for a button on its own, 4% for one inside a group.
2. A ring of light spreads out from the point you touched over 0.6 s, and the light under your finger comes up in 0.12 s.
3. The light behind the glass (`TouchLight`, drawn in `TouchBarView.swift`) moves to your finger and brightens.
4. If the theme has sounds on, the tap sound plays.

While you hold it, the glass follows your finger. Slide sideways and the button shifts a few points that way and stretches like a drop: up to 12% wider and 7% shorter. The stretch goes through `tanh`, so it levels off instead of growing forever if you drag far.

```swift
let stretch = abs(tanh(tx / 60))
.scaleEffect(x: 1 + k * 0.12 * stretch, y: 1 - k * 0.07 * stretch)
.offset(x: k * 7 * tanh(tx / 45), y: k * 2 * tanh(ty / 25))
```

`tx` and `ty` are how far the finger moved, and `k` is the theme's `bounce` (0 to 2). The minimal style uses about half these numbers.

When you let go it springs back on a softer, wobblier spring (`Springs.release`, response 0.48, damping 0.42) and the light fades over 0.55 s. The action runs only if your finger lifted over the button, with a little slack around it. Lift outside and nothing happens, which is how you cancel a press. Buttons in a scrolling strip don't stretch and don't fire if you were scrolling.

Brightness and volume work as sliders too: press and slide sideways more than 6 points and the button stops being a button and passes the movement on instead.

### Buttons in a group

Buttons that share one glass capsule (brightness, volume and mute, for example) don't each have their own glass. Pressing one makes a drop of glass bulge out of the group: a glass shape that sits at 60% size and invisible, and grows to full size when pressed. The first and last button follow the capsule's rounded ends when they light up.

### The glass itself

`GlassBackground` draws the glass in layers. Most of them read `glow`, so they brighten as you press and fade when you let go.

| Layer | At rest | Pressed |
| --- | --- | --- |
| Fill | A light gradient from top to bottom | A bit thicker |
| Top highlight | A thin white line of light | Same |
| Light under the finger | None | A round light at the finger that grows from 14 to 40 points |
| Ring | None | A ring spreading out from the finger and fading |
| Edge | Thin and faint | Thicker, catches the light |
| Shadow | A soft shadow below | Plus a colored glow |

The light layers use the `plusLighter` blend mode, which adds light on top of what's below instead of covering it. That's most of what makes it read as glass. The theme's `glass`, `edge`, `glow` and `shadow` values multiply each layer, so the same code draws a bright glass theme and a quiet one.

The minimal style is drawn differently: clear in the middle, thicker toward the edge, bright at the top edge and with reflected light at the bottom. It's closer to the glass in macOS 26.

The slider knob turns into a lens while you hold it: 30% wider, 18% taller and mostly see-through, then it shrinks back on the same springs.

### Other press effects

A theme can set `"press"` to `liquid` (all of the above), `pop` (grows, no stretch), `shake`, `wobble` (tilts 4 degrees) or `none`. With fluid motion the symbol on the button also bounces once each time its action runs.

## The flow between apps

When the front app changes, its buttons don't all swap at once. A wave runs from left to right and each button changes as the wave reaches it. One number drives the whole thing: `t` in `Flow`, which goes from 0 to 1 over the change.

Each button works out its own progress from `t` and its position on the bar, `x` (0 at the left edge, 1 at the right):

```swift
func progress(at x: CGFloat) -> CGFloat { min(1, max(0, (t - x * 0.5) / 0.5)) }
```

The wave takes half the time to cross the bar and each button takes the other half to change. The leftmost button starts at `t = 0`, the rightmost at `t = 0.5`.

`FlowingButton` turns that progress into a shape. The old button gets squeezed toward its right edge (45% narrower, 22% shorter), blurs by up to 5 points and fades. The new one opens out from its left edge the same way in reverse. Both go through a smoothstep curve (`3r² − 2r³`) so they start and end softly.

The new buttons start showing before the old ones are gone, so the bar never goes dark in between. `LiquidSwap` does that with a gradient mask over both sides whose edge moves along with the wave.

This is done with `visualEffect`, which can read where a view is on the bar without rebuilding it. SwiftUI's built-in transitions like `.opacity` or `.slide` would play every button at the same time.

The same wave plays when GlassBar starts and when the Mac wakes (`EntranceFlow`), across the whole bar this time: the buttons come in from left to right on a slow spring (`Springs.entrance`, about 1.1 s), then everything is still.

## Panels growing out of buttons

With fluid motion a panel grows out of the button that opened it and shrinks back into it when it closes. GlassBar remembers where the last button you let go of was for 0.6 s (`PressOrigin`), and the panel starts from there.

The `.morph` transition doesn't draw anything itself. It only animates a progress value, `morphProgress`, from 0 to 1. `GrowOut` inside the panel reads it every frame and:

- scales the panel from 82% to full size, anchored at the button
- masks it with a capsule that widens from the button's edges to the panel's
- takes the blur from 3 points down to none

So it looks like the button itself is growing. Closing runs the same thing backwards.

There's a gotcha here: the view that has the transition never sees its own progress change. Put the panel in a stack and the transition on the stack.

Some other changes use the same idea:

| What | When | Where |
| --- | --- | --- |
| The Siri pill travels out of the Siri button to the middle | Siri starts listening | `GrowOut(travels: true)` |
| The Control Strip unfolds right to left like a fan | You open the collapsed strip | `Unfold` |
| What a panel covers fades out first, in 0.16 s | A panel opens over part of the bar | `.fluidOut` |
| Dock icons glide to make room | An app opens or quits | `Springs.dock` in `DockView.swift` |

Panels use a slightly longer, softer spring with fluid motion (response 0.58, damping 0.8) than without (0.45). Springs are used instead of fixed curves because they slow down and settle like a real object, where a timed curve stops dead.

If you want to look at a transition frame by frame, start the app with `-testSlowMotion 4` and the panel springs run four times slower.

## Keycaps

The Keycaps theme uses the same `LiquidPress` but behaves like a keyboard. Keys don't stretch or follow the finger. They go down at once (`Springs.keyDown`, response 0.14, hardly any overshoot), shrink by 3.5%, and the label on top goes down with the key's top face. How far a key travels comes from the theme's `shadow` (`keyDepth` in `Keys.swift`). Light seeps out around the held key, and on release it springs back up, wobbling more as `bounce` goes up.

When keys change, the old ones sink into the bar and the new ones come up behind them. The ripple starts at the key you just pressed and spreads both ways, like a stone in water (`KeyWave`). If there was no recent press it sweeps from the left instead.

`KeyTravel` works out where a key is on that trip. `rest` is 0 in place and 1 all the way down:

```swift
y = 11 * rest * rest - (arriving ? 4 * sin(.pi * q) * q * q * q : 0)
scale = 1 - 0.06 * rest
```

Coming up it overshoots by up to 4 points before it settles, and it catches the backlight in a short flash just before it lands. Dock icons in Keycaps come up out of the bar the same way when an app launches.

## Apple's Liquid Glass

The glass in GlassBar is drawn by hand. Apple's `glassEffect(.regular.interactive())` only exists on macOS 26 and later, and GlassBar runs on macOS 14.

I tried Apple's glass on the Touch Bar in December 2026. With the glass behind the button and GlassBar's own gesture on top, it drew fine but didn't react to touch at all. With the glass inside the button's content it reacted: it grew and filled with light on press and stretched when dragged, and GlassBar's own gesture still worked alongside it. One problem: some buttons grew so much they spilled out of the 30 point bar and got clipped top and bottom, probably because it was made for windows and not a strip this thin. CPU and memory were the same as with the hand-drawn glass.

So it stays hand-drawn for now. If it comes, it would be for the Liquid theme on macOS 26 only.

## Keeping it light

GlassBar idles at about 0.3% CPU and under 80 MB of memory. Most of that comes from a few habits:

- **Every animation ends.** If you add one, make sure it stops.
- **The lights behind the glass go to sleep.** They drift for 20 s after a touch or an app change, then hold still where they are (`AnimatedLayers.swift`). While drifting they're drawn at 8 frames a second, not 60, since slow movement looks the same. Even that costs TouchBarServer around 4% CPU while it runs.
- **Read positions in `visualEffect`.** The wave and the grow-out effects read where a view is without rebuilding the view tree.
- **Short beats long.** Every frame redraws the whole bar, so a shorter animation is cheaper, full stop.

The clock is a good example. SwiftUI's `numericText` transition rolls the digits nicely, but it runs for about a second whatever duration you give it, and every frame of it redrew the bar. With the clock changing every minute it was most of GlassBar's idle CPU in Dock mode. I measured four options in the 8 seconds around a minute change:

| Transition | Bar layouts | CPU in those 8 s |
| --- | --- | --- |
| `numericText`, ease out 0.3 s | 65 | 6.6% |
| `numericText`, linear 0.2 s | 61 | 5.9% |
| `.opacity`, ease out 0.3 s | 22 | 2.1% |
| none | 2 | 0.3% |

The clock and battery now fade instead of rolling. Dock mode went from 1.2–1.5% CPU averaged over a minute to 0.36%.

If you want to check your own change, watch both processes:

```sh
ps -o %cpu,rss -p $(pgrep -x GlassBar),$(pgrep -x TouchBarServer)
```

Measure the few seconds around the animation separately from a quiet stretch. An average over a minute hides short bursts.

## Motion settings in a theme

A theme can't add new animations, only choose how the existing ones play. All fields are in [THEMES.md](THEMES.md).

| Field | Values | Default | What it does |
| --- | --- | --- | --- |
| `motion` | `standard`, `fluid` | `standard` | Panels grow out of buttons, apps flow into each other, the Dock glides |
| `style` | `classic`, `minimal`, `keys` | `classic` | How the glass is drawn and how a press feels |
| `press` | `liquid`, `pop`, `shake`, `wobble`, `none` | `liquid` for glass | What happens on press |
| `bounce` | 0 to 2 | 1 | How much a button stretches and wobbles (with `liquid`) |
| `glow` | 0 to 2.5 | 1 | The light under the finger and the ring |
| `edge` | 0 to 2.5 | 1 | The light on the edge |
| `glass` | 0 to 2.5 | 1 | How thick the glass fill is |
| `shadow` | 0 to 2 | 1 | The shadow, and how tall keys stand in `keys` |

For example a soft glass theme that squishes a lot:

```json
{
  "style": "minimal",
  "motion": "fluid",
  "press": "liquid",
  "bounce": 1.6,
  "glow": 1.3
}
```

A note on springs, since they're everywhere above: response is roughly how long the spring takes, and damping is how much it wobbles. Damping near 1 doesn't overshoot at all, around 0.4 it bounces a couple of times before settling.
