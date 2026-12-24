# Test results, night of 24 December 2026

Everything here ran on one Mac (M2 Pro) with a drawn puppet, without a camera or a real person. "Simulated iPhone" is Apple's simulator on the same Mac. **Nothing was physically verified overnight.**

## Status

| Part | Built | Automatically tested | Simulated | Physically verified |
|---|---|---|---|---|
| Live picture with graphics on it | yes | yes | Mac, simulated iPhone | no |
| Rear 0.5x choice and setup advice | yes, for a real iPhone too | choice and advice only | no, the simulator has no camera | no |
| Overdrive and collisions | yes | yes | yes | no |
| Lumen Run over the picture | yes | yes | yes | no (the older version was played once) |
| iPhone video to the Mac | yes | yes | yes, inside one Mac | no |
| Two players, best of three | yes | yes | two puppets, one round | no |
| Hand pointer and poses | yes | yes | yes | no |
| Behind-me effect | yes | drawing, with a made-up outline | no | no |
| HDMI to a TV, AirPlay | yes | no | no | no |

## Automatic tests

All 157 pass in a release build. The Mac app, the unsigned iPhone app and the unsigned Apple TV app build.

## Alignment

A marker on a filmed wrist and the game's graphics for that wrist were within 1.2 pixels, in 36 combinations of position, screen shape, mirroring and fit. Boxes were drawn within 2.5 pixels of where they collide.

## Overdrive with simulated players

| Player | Avoided |
|---|---|
| Careful | 343 of 343 |
| Careful, shaky joints | 343 of 343 |
| Occasional mistakes | 264 of 284 |
| Reacts very late | 239 of 268 |
| Clumsy | 112 of 227 |

120 more rounds had 1,741 obstacles of all 14 patterns and 187 hits. None hit a player who was clear of the obstacle, and careful players were never hit. Standing still always loses. Hiding from the camera scores 0. Replaying saved joints gives the same score.

The simulated players know the rules and react in a set time, so this tests the rules, not how hard it feels.

## Speed

| Measured | Result |
|---|---|
| Pictures a second over 20 minutes, fixed version | 60 middle, 59 lowest |
| Joints ready to picture drawn, same run | 10.2 ms middle, 17.2 ms highest one-second reading. An earlier run gave 7.2 and 18.1 |
| Graphics chip, 1080p balanced | 0.34 ms middle, 0.88 ms slowest 5% |
| Graphics chip, 4K high | 1.40 ms middle, 2.29 ms slowest 5% |

Camera and body detection are not in these times, because the puppet has neither.

## Memory

| 20 minutes of Overdrive, over and over | At the start | At the end |
|---|---|---|
| Before the fix | 233 MB | 336 MB, still growing |
| After the fix | 229 MB | 264 MB, moving between 208 and 287 MB without a steady rise |

The growth came from animated words: every size kept its own font. Longer sessions were not tested.

## iPhone video, both ends on one Mac

| Measured | Result |
|---|---|
| Simulated iPhone to Mac app | 60 pictures a second, 12 to 14 ms from capture to picture with joints |
| 720p, 60 a second, tool only | 7 to 12 ms middle, 12 to 16 ms slowest 5% |
| 1080p, 60 a second, tool only | 9 to 13 ms middle, 19 to 23 ms slowest 5% |
| 1% of packets lost on purpose | about 98% of pictures shown |
| 3% lost on purpose | 95 to 99% of pictures shown |

Cutting the simulated iPhone off mid-game paused the game. It reconnected without a code in the first seconds after it came back, and the game stayed paused until someone continues. Real Wi-Fi will be slower.
