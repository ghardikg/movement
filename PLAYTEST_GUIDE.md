# Playtest guide

## Start on the Mac

    ~/Desktop/Movement/Tools/play-on-mac.sh

macOS asks for the camera once. Connect the TV by HDMI first and turn on its Game Mode; the game then opens on the TV by itself. In a game: Space pauses, Esc leaves, D shows what the hit rules see.

## Put it on the iPhone

This has not been done yet. It is free with your Apple Account, and the app then works for 7 days before it needs installing again.

1. On the iPhone: Settings, Privacy & Security, Developer Mode, turn on, restart.
2. Plug the iPhone into the Mac. Open `Movement.xcodeproj` in Xcode.
3. In the project's Movement target, under Signing & Capabilities, choose your Personal Team.
4. If Xcode reports a signing error about "resource fork" or "detritus", choose Xcode, Settings, Locations and make sure Derived Data is not on the Desktop.
5. Pick your iPhone at the top and press Run. If the iPhone refuses to open it: Settings, General, VPN & Device Management, trust your own account.

## Use the rear 0.5x camera

It is the default on the iPhone. To check or change it: **Camera check** on the first screen, lens buttons at the top right. When the iPhone is the Mac's camera, the lens menu is on the iPhone's own screen and in the Mac's **Camera and TV**. The app never imitates 0.5x by zooming: if the lens is missing it uses rear 1x and says so.

## Ways to connect

- **iPhone camera, game on the Mac**: choose that mode in **Camera and TV** on both devices. The first time, compare the numbers and press Allow, or scan the code.
- **iPhone only**: Control Center, Screen Mirroring, pick the TV. AirPlay adds delay that no app can remove. Use the wired Mac way for the best feel.
- **Mac only**: nothing to connect except HDMI.

## Five minutes

1. **Camera check (1 min).** Stand where you would play. Do the instructions make sense? Does the frame turn green? Walk too close, too far left, and hide your feet: does the advice match?
2. **Line-up (30 s).** Start Lumen Run and hold your hands still. Do the rings sit on your fists, also near the edges of the picture?
3. **Overdrive tutorial (1 min).** Six moves. Was anything unclear?
4. **Overdrive Classic, Easy (1 to 2 min).** Every hit: did the obstacle really touch you? Every near miss: was it fair? Turn on D for one round if something feels wrong.
5. **Hands (30 s).** On the results, raise a hand and choose Play again by resting on it. In a game, hold your left arm out and down to pause.
6. **Lumen Run (1 min).** Do punches register now? "How it went" lists every miss with its reason.

Worth writing down: the room's light, distance, which camera, and the time of anything unfair. The last 10 rounds of each game are saved as joint positions, never pictures, in `~/Library/Application Support/Movement/Playtests` and can be judged again with `swift run --scratch-path /tmp/movement-build stagebench replay <round.json>` in `MovementKit`.

## Only a real test can answer

Real people in a real room, the 0.5x lens, Wi-Fi between iPhone and Mac, heat after 20 minutes, HDMI and AirPlay delay, and whether the difficulty is fun.
