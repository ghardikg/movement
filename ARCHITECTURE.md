# Architecture

How the parts fit together. What was measured is in TEST_RESULTS.md, what is missing in KNOWN_ISSUES.md.

## Flow of one camera picture

1. **Camera** (`MotionCapture/CameraSource`) delivers a picture with its capture time. Late pictures are dropped, never queued.
2. **Detector** (`BodyDetecting`: Apple Vision, or MediaPipe) finds joints in that picture.
3. **Tracker** (`MotionCore/BodyTracker`) gives bodies steady player numbers, smooths, and fills gaps of up to 0.15 s.
4. `TrackingFrame` carries the joints **and the very picture they came from**. Drawing uses that pair, so graphics cannot run ahead of the person.
5. **Game rules** (`GameCore/OverdriveRun`, `GameCore/LumenRun`) judge the joints.
6. **Drawing** (`GameRender/StageRenderer`, Metal) draws the picture, then the game's elements, in one pass. SwiftUI adds words on top.

## One coordinate system

Everything goes through `Arena/Space.swift`:

- **Camera space**: x to the TV's right, y down, in picture heights. What the detector reports, mirrored.
- **Player space**: body lengths (neck to hips) from the player's standing shoulder centre. x right, y up, z away from the TV. Obstacles and lights live here, so they fit each body.
- `PlayerSpace` converts player to camera space, `Eye` adds depth, `ScreenMap` converts to screen pixels, with mirroring and letterboxing or filling.

The renderer, the words and the collision engine use these same functions. `StageTests` films a marker on a drawn wrist and checks that the graphics cover the same pixels.

Lens distortion: iPhone pictures already come corrected by iOS where the system does that. `MotionCore/LensDistortion` exists for formats that report distortion. Picture and joints always stay in the same, uncorrected pixels, so nothing is corrected twice.

## Collisions (`Arena`)

- `Body` turns joints into 16 capsules and circles, each with its own confidence.
- `Solid` is a box in player space. A `Moving` obstacle answers "where are you at time t", so contact is tested along the way, not only at camera pictures.
- `ContactTracker` needs contact that is deep enough or long enough. Doubtful parts need more. Guessed joints alone never cause a hit.
- One obstacle can hurt a player once, and a short protected time follows.
- If a player is not visible for 0.7 s the game waits, counts down, and brings the obstacle back. Leaving the picture therefore earns nothing.

## Overdrive (`GameCore/Obstacle`, `OverdriveRun`)

`Course` builds obstacles from 14 patterns. Before one is used, a planner checks that some body position gets past it, reachable from the previous one in the available time, inside the room that is there. Bodies are judged against obstacles at the moment the picture is shown. Every round is saved as seed, settings, joint positions and pauses (`OverdriveLog`, no pictures), and `replay` gives the same score again.

## Lumen Run

Rules, charts, reach measurement and hit windows are the ones from before. Hits are judged at capture time. Only the drawing changed.

## iPhone as the camera

`PoseLink` carries joints in small encrypted packets. `VideoLink` compresses the picture in hardware (HEVC, else H.264), adds repair pieces, adapts quality to loss and heat, and pairs each picture with its own joints by capture time. Joints never wait long for a picture. If video fails, the game goes on with joints only.

**The iPhone finds the bodies, not the Mac.** Measured on one Mac playing both parts, this was 7 to 12 ms faster than sending video first and detecting on the Mac, and joints keep arriving when video breaks. Real devices could change that.

## App

`AppModel` connects the parts. `MenuScreen` is the lobby, players and settings. `StagePane` is the game on whichever screen shows it. `HandControl` turns `HandPointer`, `DwellSelector` and `PoseButtons` (pure logic in MotionCore) into a pointer. Players, levels and scores are one local JSON file (`GameCore/Progress`).

| Folder | Job |
|---|---|
| `MotionCore` | Tracking maths, camera choice, setup advice, hand pointer |
| `Arena` | Coordinates, body shapes, collisions |
| `MotionCapture` | Camera, detectors, person outline |
| `GameCore` | Rules of both games, progress, replays |
| `GameRender` | Metal drawing, scores and results |
| `PoseLink`, `VideoLink` | iPhone to Mac |
| `stagebench`, `linkbench`, `trackbench` | Mac tools for pictures, films and measurements, without a camera |

The Apple TV app still builds but is not developed further.
