# Known issues

## Not verified on real hardware

Everything overnight was tested with drawn puppets. No camera was switched on and nothing was installed on the iPhone.

- Rear 0.5x lens, 60 pictures a second, exposure, focus and heat on a real iPhone.
- Tracking of real people in Overdrive: crouching, arms in front of the body, two people close together.
- Video over real Wi-Fi. So far it only ran inside one Mac.
- HDMI on a real TV, AirPlay, and the delay of both.

## Weak spots

- **Difficulty is a guess.** The puppets react in a set time and do not get tired. Expect to adjust speed and gaps after the first real rounds.
- **"Perfect" is given easily.** It means you were clear of the obstacle early. The puppet gets it nearly always.
- **Depth is not measured.** One camera sees left, right, up and down. Stepping towards the TV does not dodge anything.
- **Two players share the width.** On a narrow picture, side steps become small. Stand well apart. The game cannot stop people from bumping into each other.
- **Crossed players.** Players who swap sides are followed by movement, size and shirt colour. Similar clothes can still confuse it.
- **Behind-me effect.** The outline of a person comes a moment after the picture, so edges trail on fast moves. Off by default. Its drawing is tested with a made-up outline, not with a real person.
- **Hands-free menus** keep the camera on in the menus, so they are off until you turn them on.
- **The key that identifies a device** for the iPhone link is stored in the app's settings, not in the Keychain. Good enough at home, but worth moving before any release.
- **Benchmark films** are still written to disk while the guided benchmark runs, and deleted afterwards unless you keep them. Games never record pictures.
- **Older hidden joints.** With the feet out of view, Overdrive starts after 7 seconds anyway and simply does not test hidden legs.

## Not built

- Goal Rush, the optional third game.
- Turn-based play and separate difficulty for each player.
- An automatic comparison report between lenses.
- A choice of default detector: still waits for the guided benchmark with a real person.
