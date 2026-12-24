# Movement

A motion-game engine, and Lumen Run, the first game on it. A camera watches the player, the TV shows the game.

## Three ways to play

1. **Mac only.** The Mac's camera tracks you and the Mac shows the game, full screen on a TV connected by HDMI. An iPhone can also be the Mac's camera through macOS itself (Continuity Camera), with nothing installed on it.
2. **iPhone camera, game on the Mac.** The iPhone finds your body and sends only joint positions over Wi-Fi. The Mac shows up by itself, or scan its QR code. Known devices reconnect without asking. Packets are encrypted, never resent and never queued.
3. **iPhone only.** The whole game runs on the iPhone, mirrored to the TV with AirPlay.

The first screen remembers the mode, camera, screen, players, level and TV delay. The native Apple TV app is paused: its code is kept and still builds, and its link is off unless the app starts with `-appleTVLink YES`.

## Parts

| Folder | Job | Knows nothing about |
|---|---|---|
| `MovementKit/Sources/MotionCore` | Tracking maths: matching, filtering, prediction, moves, metrics | camera, screens, games |
| `MovementKit/Sources/MotionCapture` | Camera, body detectors, detector comparison | games, screens |
| `MovementKit/Sources/GameCore` | Lumen Run rules, charts, the snapshot format | camera, drawing, network |
| `MovementKit/Sources/GameRender` | Draws a snapshot | camera, network |
| `MovementKit/Sources/PoseLink` | Encrypted iPhone-to-Mac link, and the older phone-to-TV link | what the packets mean |
| `MovementKit/Sources/VideoLink` | Camera picture from iPhone to Mac: hardware codec, repair of lost pieces, pairing with bodies | sockets, screens, games |
| `MediaPipeBackend` | Google MediaPipe behind the same detector interface | everything else |
| `App`, `TV` | The iPhone app, and the TV app for Apple TV or a Mac | |

## How tracking works

1. The camera runs at 60 fps with a shutter of at most 1/120 s. Center Stage is off, because its panning looks like player movement. Late frames are dropped, never queued.
2. A detector finds bodies. `BodyDetecting` is the only thing the engine knows about it.
3. `BodyTracker` matches bodies to players by motion, size and shirt colour, undoes left/right limb swaps, drops impossible joints, smooths each joint according to its speed and confidence, and carries a joint for up to 0.15 s when the detector loses it.
4. Once a game starts, players are locked. A passer-by cannot take a slot, and a player who leaves gets the same slot back.
5. Smoothing adapts to how noisy each joint is: strong while still, light while fast. Hits have their own section below.
6. Positions are drawn slightly ahead to hide delay. The lead is capped at 80 ms and damped.
7. Scoring compares a move with what the TV was showing at that moment, using the TV delay setting.

## How hits work

The whole path of the fist between two camera frames is tested against each light, and only the part inside the allowed time counts. If the camera loses a fast hand for up to a quarter second, the path between the two sightings is used. A hit needs a real punch: fast at some point in the last 0.16 seconds, and moved towards the light. One punch takes one light. Resting hands, drifting hands and leaning do not score. A hand the camera is unsure about gets a smaller hitbox.

Lights sit at 80 to 88% of each player's own comfortable reach, measured while standing still and then with both arms stretched out. A light arrives where you hit it exactly when it can first be hit, and waits there until it no longer can.

Press D in a game for the hit overlay. After a song, "How it went" lists every missed light with the reason, and judges the same movements again under other hit rules. The last 10 songs are kept as joint positions in `~/Library/Application Support/Movement/Playtests`. `trackbench replay <song.json>` does the same in a terminal, and `trackbench hits` compares the rules on simulated punches.

## Measuring delay

Diagnostics times camera, body detection, network, tracking and game, and drawing separately, plus the whole way from move to drawn picture. **The TV's own delay cannot be read by any app.** It says "Not measured" until you run the delay test, which flashes the TV and watches it with the camera. Network times compare two clocks, and the possible error is shown.

## The guided benchmark

It films you following spoken prompts: standing still, punches, swings, jumps, squats, leaning, hidden arms, leaving and returning, and two players swapping places. Apple Vision and both MediaPipe models are then marked on the same film. Films are deleted unless you keep them. Results and joint positions stay in `~/Library/Application Support/Movement/Benchmarks`, and `trackbench rescore <joints.json>` marks them again after a tracking change. In mode 2, run it on the iPhone, because the film is there.

## Results so far

### Hits, after the first real playtest (simulated punches, no real footage)

Share of lights the simulated fist visibly touched that gave points:

| Punches | Before | New rules, old hitbox | New rules, hitbox +30% |
|---|---|---|---|
| Normal, 30 frames a second | 94% | 100% | 100% |
| Fast, 30 frames a second | 92% | 100% | 100% |
| Heavy blur, 30 frames a second | 22% | 98% | 100% |
| Clean picture, 60 frames a second | 100% | 100% | 100% |

Punches that stopped clearly short scored 0.4% of the time or less, and swaying hands never did. The blur model is a guess at what a camera does, so the size of the gain on a real person is not known.

A separate fault was in the drawing. 0.1 seconds after the beat, a light was drawn about half a body length (neck to hips) from where the game checked for it.

### Second round, puppet only (no camera, no real person)

| Check | Result |
|---|---|
| Wobble while still, 60 frames a second | 12.9 before, 10.0 now (thousandths of a torso) |
| Lag error while punching, 60 frames a second | 37.3 before, 30.0 now |
| The same two with a noisier picture | 26.0 to 23.3, and 44.4 to 43.5 |
| Full song in mode 2, simulated iPhone to Mac app on one Mac | every note hit, 60 updates a second, link about 0.5 ms |
| Delay test with a built-in 80 ms delay | read 76 ms on the Mac, 81 ms in the simulator |

The link number is inside one computer and says nothing about Wi-Fi. Filling the TV was tested in a full-size window on the Mac's own screen, not on a real TV.

### First round

Measured on Hardik's Mac, 23 December 2026. **Nothing here was measured on an iPhone.** The figures are drawn, not real people, so detector accuracy in a real room may differ a lot.

| Rendered clip | Detector | Middle wrist error* | Wrists missed | Missed after tracker |
|---|---|---|---|---|
| Fast swings | Apple Vision | 0.064 | 43.8% | 3.4% |
| | MediaPipe Lite | 0.220 | 0% | 0% |
| | MediaPipe Full | 0.096 | 0% | 0% |
| Two players crossing | Apple Vision | 0.057 | 66.9% | 26.5% |
| | MediaPipe Lite | 0.210 | 4.7% | 5.5% |
| | MediaPipe Full | 0.116 | 4.6% | 3.7% |

\* In torso lengths, detector alone, counting only wrists it found.

On these clips the tracker fills gaps, but it does not make a found wrist more accurate: in fast swings with Apple Vision the middle error rises from 0.064 to 0.156, partly because the filled-in positions now count, and partly because smoothing adds a little lag.

| Time per frame on the Mac | Middle | Slowest 5% |
|---|---|---|
| Apple Vision (Neural Engine) | 5.5 to 6.5 ms | 5.9 to 11.7 ms |
| MediaPipe Lite (CPU) | 17.8 ms | 18.4 ms |
| MediaPipe Full (CPU) | 23.4 ms | 23.9 ms |

Direct TV link: 0.3 ms middle, 0.7 ms slowest 5%, 60 packets a second. That is the simulator and the TV app **on the same Mac**, so it shows the code adds almost nothing. It says nothing about Wi-Fi.

Not measured: the Mac camera, anything on the iPhone, real people, a real TV over HDMI, AirPlay delay, Wi-Fi delay.

**Detector choice: still open.** Apple Vision is the default because it is much faster and adds nothing to the app. MediaPipe Full found far more limbs on drawn figures. The guided benchmark with a real person decides it. MediaPipe's privacy file also declares that it collects performance data for analytics, which matters before any release. RTMPose was considered from its documentation only, not run: it would need converting to Core ML first.

## Running things

On the Mac, with its camera: `Tools/play-on-mac.sh`. Space pauses, Esc leaves the game. Mac cameras usually run at 30 fps with no shutter control, so expect fast moves to track worse than on an iPhone at 60 fps (expected, not measured).

Open `Movement.xcodeproj`. Scheme `Movement` is the iPhone and Mac app, `MovementTV` is the TV app (Apple TV or My Mac). The simulator has no camera, so a labelled demo puppet plays.

Tests (keep the build folder off the Desktop, since iCloud breaks code signing there):

    cd MovementKit && swift test --scratch-path /tmp/movement-build

Detector comparison on the Mac:

    Tools/compare_detectors.sh <work folder> <python with mediapipe> <folder with lite.task and full.task>
