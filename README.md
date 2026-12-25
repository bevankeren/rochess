# BeverlyHub — RoChess! (v2.6.0)

Hybrid Stockfish 19 VPS + Cloud + Independent Offline Luau Chess Engine with dynamic mode-colored board arrows, draggable interactive Tactical HUD & live FYI callouts, Dynamic Auto-Adapt Strength, Anti-Engine Turbo, Auto-Farm Elo (Anti-Rungkat), and safe Auto Play.

## Loader

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/bevankeren/rochess/main/rochess.lua"))()
```

## Offline engine (v2.6.0)

`PureChess` runs entirely inside the client and needs no network. It is used when the VPS and Cloud are unreachable, under 8 seconds on the clock, or with `Engine Mode = Luau`.

- **Evaluation**: a small neural net (768 inputs → 36 × 2 perspectives → 1, `vector` maths) trained on positions from the engine's own self-play, plus a hand-written rule that drives a lone king to the edge when mating material is left.
- **Search**: iterative deepening with aspiration windows, transposition table, staged move ordering with static exchange evaluation, killer / counter-move / history heuristics, null-move, late-move, futility and razoring pruning, and a quiescence search that answers checks.
- **Depth**: `Offline Luau Depth` is a ceiling (default 24); the thinking-time budget normally stops the search first. A request for depth 3 or less runs without forward pruning, which is what Auto-Farm `Play Weak` uses.

Source layout: `src/02_engine.lua` (board helpers, opening book, farm blunder picker), `src/02b_engine_net.lua` (net weights), `src/02c_engine_search.lua` (search).

## Highlights (v2.2.0)

- **Dynamic Mode Colors**: Board arrows and square highlights automatically change color per active engine/mode (Gold on forced Mate, Crimson Red on Turbo, Orange on Auto-Farm Throw, Electric Cyan on Stockfish 19 VPS Full, Emerald Mint on GM Shaper, Purple on Offline Luau, Amber on Fallback). Toggleable inside `Visuals`.
- **Draggable Interactive Tactical Status HUD & Live FYI**: Sleek 2-row floating HUD card (`396x62`) with glowing mode accent strip, pulsing status dot, live Eval Pill, drag-anywhere + double-click reset (auto-hides instantaneously if dragged over an Auto Play target square), and real-time interactive Indonesian FYI alerts (Checkmate otw, Opponent Mate Danger, Blunder Detected, Ponder Hit `0ms`, Critical Only-Move, Draw / 50-Move / Endgame warnings, Clock Drama, Auto-Farm status, and more).
- **Auto-Farm Elo + Anti-Rungkat Guard**: Dedicated `Auto-Farm` tab with persistent cross-teleport state (`farm_state.json`), jittered `+Elo` controlled-loss cycles (`Blunder + Resign`, `Play Weak ~900`, `Late Resign`), `PureChess.pickHumanBlunder` plausible blunder picker, 7 Anti-Rungkat arming guards guaranteeing net-positive Elo, periodic 20-45s human breathers, randomized 3-9s inter-game delays, and optional `Stop At Target Elo` cap.
- **Hybrid Engine Router**: Stockfish 19 VPS (MultiPV 1/2/3 + speculative ponder preemption) -> Stockfish Cloud fallback -> Independent Offline Luau engine (`PureChess`, see above).
- **Dynamic Auto-Adapt Strength**: Automatically escalates `PlayStyle` against sharp/engine opponents or worse evals and smoothly eases back when comfortably winning.
- **Anti-Engine Turbo & Ponder Prefetch**: Early Suspect + Engine detection from `ply >= 9`, TC-relative clock pressure with hysteresis, 0ms ponder hits even under `<8s`, and fast VIM click mode.
- **Cross-Server Teleport Persistence**: Automatic `queue_on_teleport` reload across `RequestedFromServer`/`Started`/`InProgress` teleports with persistent startup attach and farm auto-resume.
- **Safety & Reliability**: Focus-safe Auto Play & Auto-Queue (`WindowFocusReleased` pause), self-menu occlusion auto-hide, `AutoGen` race guard, forced-recalc deadlock fix, `SaveManager` loading order, and aligned watchdog recovery.
