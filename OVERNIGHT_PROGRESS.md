# Overnight progress, 24 December 2026

## Implemented

- Your live camera picture is the background of both games, with everything drawn over your body.
- Rear 0.5x lens as the iPhone's default, lens choice, and a guided camera check.
- Overdrive: 14 obstacle patterns, tutorial and Classic, Endless, Time Attack, Precision, Versus, Co-op.
- A body collision engine with a debug view (D) and rounds saved as joints, never pictures.
- Lumen Run over the live picture, with its hit rules unchanged.
- Encrypted iPhone video to the Mac, paired with the joints it belongs to.
- Lobby, players, levels, achievements, daily challenge, settings, hand pointer, best-of-three matches.

## Bugs found and fixed

- iPhone video could restart its encoder for ever while warming up and never show a picture.
- Two players could be swapped when both appeared in the same picture.
- Memory grew during play, because every size of an animated word kept its own font.
- Results showed a frozen red edge, and game buttons covered the lives.
- The permission texts still said only joints leave the iPhone. They now say the picture goes to your Mac.

## Decisions

- Goal Rush was left out, so the time went into two games.
- The iPhone finds the body, not the Mac: 7 to 12 ms faster in the one-Mac test.
- Apple Vision stays the default detector. The choice still waits for the benchmark with a real person.
- Hands-free menus and the behind-me effect are off by default.

## Not done or not proven

See KNOWN_ISSUES.md. Most important: no real camera, person, iPhone, Wi-Fi or TV was involved.

## Going back

Checkpoints from before and during the night are in `~/Library/Application Support/Movement/Checkpoints.git`.
