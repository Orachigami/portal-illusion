# Portal crossing plan (batches A to F executed - I-4 and J-5 both decided by you)

Goal: a teleport fires only when the camera really passes through the portal
aperture. Today's "cross on plane" trigger also fires when the camera crosses
the infinite extension of the plane far from the portal; this plan fixes that
without adding a new dependency, and lists the cases that must be decided.

Live status: nothing in this file is verified in the game. Offline reasoning
from the code only, per the current instruction to not run live tests.

---

## A. What the two triggers are today (facts)

- `main.plane_state(points, cam_pos, prev_pos)` - src/main.lua:39-55
  - `d = dot(cam - centroid, n)`, `eps = main.PLANE_EPS * info.size` (main.lua:27, 1e-3)
  - `on_plane = |d| < eps`, `crossed = (dp <= -eps and d >= eps) or (dp >= eps and d <= -eps)`
  - stateless: `prev_pos` comes from the caller.
- `portal.update` - src/portal.lua:573-590
  - `on_plane_cross(plane)` is called BEFORE `main.solve` (portal.lua:574) - deliberate:
    the crossing frame is often the degenerate sliver frame.
  - `on_fullscreen(result)` is called AFTER `portal.apply` (portal.lua:609), guarded by
    `result.fills_screen`, which is `polygon.area(poly) >= vw * vh * (1 - FULLSCREEN_TOL)`
    with the polygon already clipped to the viewport (main.lua:136). Equal area == full cover.

Three consequences, in order of importance:

1. **The plane is infinite.** No test ties the crossing to the polygon. Walking
   past the side of a portal is a crossing.
2. **The test is view-blind.** It never uses the camera orientation or the viewport,
   so a portal 50 m away and a portal 20 cm away behave identically.
3. **Both callbacks are state-firing, not edge-firing.** `on_fullscreen` fires on
   every covering frame; `on_plane_cross` fires on every sign flip.

---

## B. Fix for the false trigger (three steps, all existing functions)

**Executed 2026-12-10 20:56 (batch A)** in `src/main.lua`: `plane_state` gained
`step`, `hit`, `t`, `normal`, `front_to_back` and the eps floor (`main.FLOAT_EPS =
1e-7`); `main.cross_test` implements all three steps (`hit_margin` / `inside`,
`coverage`, `verdict`) with `main.COVER_BACK = 0.25`. 44 new offline checks, the
suite at 8896/0, bundle 104331 bytes. `portal.update` is untouched: the callbacks
still use the plane test until batch B wires `verdict`.

`hit` - segment/plane intersection:
  `t = dp / (dp - d)`, `hit = prev + t * (cam - prev)`.
  Both `dp` and `d` are already computed in `plane_state`.

`inside` - hit point vs the aperture, in-plane:
  basis from `projection.validate_points` (`ordered`, `normal`):
  `u = norm(ordered[2] - ordered[1])`, `v = cross3(n, u)`, project the polygon
  and `hit` to 2D, then `polygon.contains(poly2d, hit2d, tol)` (src/polygon.lua:153,
  built on `polygon.halfplanes` / `inside_distance`).

`coverage` - does the aperture contain the whole viewport AT the crossing:
  call `projection.project_polygon(points, { position = hit_pulled_back, rotation = camera.rotation }, projection, viewport)`
  and compare the clipped area with the viewport area (`polygon_clip.clip_halfplanes` + `polygon.area`, the pattern already in `main.reconstruct`).
  `hit_pulled_back` = `hit - s * normalize(cam - prev)` with `s = max(eps, 2 * near)`:
  exactly ON the plane the projection is degenerate.

Notes:

- The user's heuristic "top and bottom of the portal approximately the height of the screen" is the special case of `coverage`. Use containment: it also holds under roll (`wl_get_camera_rotation` returns roll first), at grazing angles, and for non-rectangular portals.
- Do NOT reuse `result.polygon` from the crossing frame for the coverage test. That frame is the degenerate one; the coverage test must re-project at `hit_pulled_back` itself. This is why the current ordering (cross callback before solve) is correct and must stay.
- `eps` floor: positions come back as float32 (what `tests/cases.lua` `float32_engine()` models). At coordinate ~1e5 cm the ulp is ~0.01 cm, so a 50 cm portal gets `eps = 0.05 cm` and camera jitter at rest can flip the sign with no motion. Floor `eps` at about `1e-7 * max(|camera coordinate|)`.
- Cost: one extra `project_polygon` per crossing frame, not per frame. A crossing is rare.

Unified view of the user's two scenarios: **coverage is an arm condition, the step is the event.** A wall-sized portal that fills the screen while the player strafes past it should not teleport. `coverage(at the crossing point)` alone covers both the fullscreen case and the cross case; `crossed AND inside AND coverage` is the single predicate.

---

## C. Cases to decide about

| # | Case | Today | Plan |
|---|---|---|---|
| 1 | fullscreen cover | `on_fullscreen` every covering frame, area test | keep, but as an edge (see D-3); it is safe on its own because the clipped polygon can only have full viewport area if the aperture contains the frustum |
| 2 | cross the plane outside the aperture | fires | killed by `inside` + `coverage` |
| 3 | re-trigger storm | `on_fullscreen` fires repeatedly | report edges: `on_cross`, `on_fullscreen_enter` / `on_fullscreen_exit` (D-3) |
| 4 | straddle: approach, stall inside `eps`, push through | `crossed` false, nothing fires | track the last DEFINITE sign (`last_sign`) and fire on that (D-3) |
| 5 | the portal itself moves (points dragged) | `prev_distance` is recomputed against the CURRENT plane, so a moving portal flips the sign with a still camera | keep `prev_distance` as state from the previous frame; return `plane_moved` so the caller can suppress (D-3, D-4) |
| 6 | crossing while looking away | fires (view-blind) | `coverage` returns false (empty projection); add a test for it |
| 7 | very close, inside the aperture, near-plane clipped | `fills_screen` true -> premature teleport | require the sign change too: the unified predicate |
| 8 | tunnelling: big step, lag spike, stale `prev_camera` | sign change still detected, but neither frame is meaningful | return `step_distance`; if `step > k * portal size`, trust only the hit/coverage test and flag `step_suspect` |
| 9 | player spawns inside the portal | `prev_camera = nil` on the first frame -> no crossing ever until leaving and re-entering | the caller seeds `prev_camera` with the post-teleport destination |
| 10 | double teleport: the engine moves the player, the camera read next frame is still pre-teleport | instant reverse crossing | one-frame `cooldown` after firing, plus explicit re-anchor (D-3) |
| 11 | two portals, overlapping | `prev_camera` is per call, but the sign state must be per portal; both can match | per-portal state keyed by layer + prefix (D-4); if more than one candidate, nearest `t` wins or refuse |
| 12 | one-way portal | `crossed` is direction-agnostic and the normal's sign depends on `cyclic_order` | report `front_to_back` and the normal, do NOT filter - the caller picks the side (D-5) |
| 13 | points invalid that frame | `plane_state` returns nil, silently no crossing | unchanged; expose `plane_state = nil` in the result so the caller can tell "no geometry" from "no crossing" |
| 14 | the portal is moved to the destination after a teleport | `plane_state` measures progress in the portal's frame: the camera parks in the eps band, `crossed` never true again (see § G) | `opts.portal_moved = true` re-anchors the state and suppresses that frame (G-1); with `opts.portal_offset` the SEAM moves the props itself and re-anchors without being told (batch F, § J-5) |
| 15 | a new portal is created at the destination | the new portal has no `prev_camera` / `last_sign`, so its first frame is undefined | a brand new portal must NOT fire a crossing on its first frame (G-1) |
| 16 | teleport storm once the portal follows the player | geometric condition re-satisfies every frame | two-part predicate `cross_candidate AND side == A` + hard bound N per frame, then `cross_storm` (G-2) |
| 17 | real world leaks along the aperture edge for one frame on each side of the teleport | `fills_screen` is a razor-thin area test (main.lua:26, 136) | hysteresis + COMMIT writing `IDENTITY_PARAMS` into every pool box (§ H) |
| 18 | player walks backwards through the portal | `crossed` is symmetric so the event exists, but nothing maps it back | reverse teleport = negated stored offset, plus a `cross_band` distance before it may fire (§ I) |

---

## D. Decisions

**Executed (batch B):** the state lives in `portal.cross_state`, keyed
`layer .. "|" .. prefix` like the box cache; a local `decide_cross` in `portal.lua` turns
the geometry into a verdict: mode filter, last definite side, and the suppressions
`portal_moved` / `cooldown` / `step_span` / `storm` reported in `cross_suppressed`.
`cross_candidate` is in the result so a caller can see a candidate the state refused.
`main.cross_test`'s `verdict` is deliberately NOT the loop's test: it embeds the
frame-pair sign change that the stored definite side replaces.

- **D-1: where the code lives.** `main` keeps it all: extend `plane_state`
  with `hit`, `t`, `step`, `normal`, `front_to_back`, and add a pure
  `main.cross_test(points, camera, prev_position, projection_opts, viewport, opts)`
  returning those fields plus `hit_margin`, `inside`, `coverage`, `verdict`. `portal`
  only wires callbacks and holds state. No `wl_*` name enters `main` (refactor invariant:
  `portal` is the only seam). **Executed (batch A):** `plane_moved` and `prev_state`
  were NOT added, because they need previous-frame state - that belongs to batch B;
  `camera` is a camera table (`{position, rotation}`, as `main.solve` takes), because the
  coverage test needs the orientation.
- **D-2: default strictness.** new default is the strict predicate
  `crossed AND inside AND coverage`. `opts.cross_mode = "plane"` restores exactly
  today's behaviour for the existing in-game script; `"aperture"` is the
  middle step (`crossed AND inside`). This CHANGES live semantics of
  `WF.portal.update` - flag it in README.md and in the in-game script note.
- **D-3: state belongs to portal, not the caller.** `portal.update` keeps
  `last_sign`, `last_fullscreen`, `cooldown`, `prev_camera`, `prev_distance` per
  portal; `opts.prev_camera` stays as an override (back compatibility + the
  post-teleport re-anchor case). Consequence: `main.plane_state` gains an optional
  `prev_state` argument instead of only `prev_pos`.
- **D-4: per-portal state key.** `layer .. "/" .. prefix`. Same camera, different
  portal state. Two portals in one scene are supported only with distinct
  prefixes (already true for the props).
- **D-5: one-way.** report, do not filter. No `front` option now.
- **D-6: eps floor** as in § B, `PLANE_EPS` stays the portal-relative term, a
  new constant covers the float32 term.
- **D-7: no deprecation alias** (consistent with the refactoring decision).
  `on_fullscreen` keeps its name and fires on ENTER only; a caller that wants
  every covering frame reads `result.fills_screen` itself.
- **Open question for the live game:** does `wl_get_camera_position()` update in
  the same frame the teleport moves the player, or one frame later? That decides
  whether the cooldown in D-3 is 1 frame or needs the explicit re-anchor. Cannot
  be answered offline.

---

## G. Today the teleport does not move the portal - the day it does

**Executed (batch B):** G-1 is the pair `opts.portal_moved = true` (suppress the crossing
on the frame that moved the props, drop the stored camera position and side, re-anchor) and
`portal.reset_plane(prefix, opts)` for a caller that re-anchors by hand; G-2 is the storm
bound `cross_window` / `cross_limit` with `cross_storm` reported. G-3 holds: the geometry
decides, the caller still owns the teleport and which side it is on. "Move beats spawn" is
ordering discipline in the caller, not a portal rule.

Fact: the in-game script moves only the player. After a teleport the camera sits on the
far side of the SAME static plane at a definite distance, so the predicate cannot
re-satisfy until the player walks back. No loop is possible today. Both planned changes
break that, in DIFFERENT ways:

- **Portal moved to the new location (same point props).** `plane_state` measures progress
  in the portal's frame: main.lua:50 recomputes `prev_distance` from the OLD camera against
  the NEW plane. A portal that follows the player parks the camera inside the `eps` dead
  zone - `on_plane` true, `crossed` false forever. The trigger goes blind, and the flip it
  eventually reports is caused by the portal moving, not by the player moving.
- **New portal created at the destination.** The old portal's state stays coherent; the
  new one has no `prev_camera` and no `last_sign`, so its first frame is undefined by
  omission. Decide explicitly: a brand new portal must not fire a crossing on frame 1.

Consequence: once the portal can move, the plane geometry is a **state input**, not a
trigger.

- **G-1: the teleport must re-anchor state, not inherit it.** `opts.portal_moved = true`
  on the frame where the points were moved: suppress the crossing for that frame, discard
  `last_sign` / `prev_distance`, re-anchor from the current camera. The `plane_moved`
  field from § D only WARNS; a warning does not stop a loop. Batch F: when the SEAM moves
  the props (`opts.portal_offset`), it re-anchors on the spot instead of asking - the caller
  cannot be trusted to know the seam moved anything, and passing `portal_moved = true`
  afterwards only costs a second dead frame.
- **G-2: mode is the authority, geometry is the trigger.** A delay does not prevent the
  storm - the two-part predicate does: `cross_candidate AND side == A`. After the teleport
  `side = B`, so the same geometry firing again is not a trigger at all. Keep the 1-frame
  cooldown as insurance only, and add a hard bound: at most N teleports per frame, then
  report `cross_storm` and stop firing - a runaway chain costs prop creation per attempt
  (`portal.ensure_chain` already reports `spawn_quota`, portal.lua:337).
- **G-3: where the mode lives.** `side` (which world the player is in) is game policy, not
  geometry, so the CALLER keeps it. `portal` keeps the plane state and must expose what the
  caller needs to maintain `side`: `front_to_back` (§ D-5) and `portal.reset_plane(prefix)`.
- **Move beats spawn.** Repositioning the existing point props is cheaper than spawning a
  destination portal, and prop creation is the heavy task (the same argument that settled
  the box pool). If several portals are needed at once, pool the portal props the way the
  boxes are pooled rather than spawning per teleport. **This is what batch F shipped** (§ J-5
  decided the same way): the destination is the same portal moved by `portal_offset`, and
  nothing in the seam spawns a portal per teleport.

## H. Fullscreen teleport: latch with a commit band, not a delay

**Executed (batch C, all three parts):** H-1 is `cover_enter` / `cover_exit` (0.999 / 0.995)
tested against `main.solve`'s new `cover_ratio`, so a measurement that dips between the two
thresholds changes nothing and the latch cannot flap; H-2 is `portal.commit_chain(prefix, opts,
pool)`, called by the loop on every COMMITTED frame in place of `portal.apply`: every pool box
holds `IDENTITY_PARAMS`, the chain's intersection IS the viewport rect, and the frame the solver
computed is measured but not drawn. H-3 stands: the ENTER edge is where the teleport happens,
never the EXIT edge. The extra lever the plan asked for is `portal.uncommit(prefix, opts)` - the
EXIT edge cannot end a COMMITTED illusion, because a COMMITTED chain keeps measuring full
coverage, so the caller gets an explicit "write the real shape next frame" call. A COMMITTED
frame is never hidden by an all-behind frame either (an identity chain has no stale picture,
it IS the illusion), and it still reports `pool_size`, which `apply_chain` would have set.


Your tradeoff is real, and the leak you describe has a specific cause:

- `fills_screen` is razor thin - `polygon.area(poly) >= vw * vh * (1 - main.FULLSCREEN_TOL)`
  with `FULLSCREEN_TOL = 1e-6` (main.lua:26, 136). The frame BEFORE the trigger shows the
  real world in a few pixels along the aperture edge; the frame AFTER the teleport shows
  the real world along the same edge on the other side. That is "starting to view the
  previous location again".
- **H-1: hysteresis.** ENTER at area >= 0.999 of the viewport, EXIT at <= 0.995. Nothing
  about to fire twice, nothing about to flicker.
- **H-2: COMMIT.** While the state is COMMITTED, write `portal.IDENTITY_PARAMS` (portal.lua:67)
  into EVERY pool box and let the image fill the viewport, so the chain's intersection is
  exactly the viewport rect. Then no sliver is possible in either direction, and the
  threshold cannot flicker, because the chain is binary: full cover or actual shape. The box
  pool already holds the spares, so this costs WRITES, not SPAWNS - the payoff of the pool
  work.
- **H-3: the teleport moment stays at the ENTER edge.** Waiting for the EXIT edge is what
  lets the player physically cross while the illusion is still running - your objection, and
  it is correct. The EXIT edge is where the illusion ENDS, never where it commits. It is
  the right place to restore the real shape (and to run G-1's re-anchor if the portal
  moved), not to teleport.

## I. Backward motion: teleport back with the exact inverse

**Executed (batch E, 2026-12-11 +01:00, offline only - no game test):** I-1 and I-3 are
in the seam, I-2 stays a caller rule, and I-4 is CLOSED by your decision (batch F) - see its
own entry below.

- **I-1 done:** the plane test stays symmetric and `portal.update` reports
  `result.cross_front_to_back` (nil on a frame whose segment did not pass the plane). No
  direction is ever filtered, so the caller can map forward -> `side = B` and backward ->
  `side = A` from one field.
- **I-2 open (caller):** the reverse teleport is the NEGATED offset the caller stored for
  the forward one. `portal` cannot hold that offset: it is the CALLER'S teleport, and a
  portal may be crossed by a script that teleports differently. What the seam can do, and
  does, is report the direction and refuse a reverse crossing it cannot trust (I-3). A test
  that asserted "three round trips land within 1e-6 of the start" would be testing the
  caller's own arithmetic, so it is not in the suite; the drift risk is documented instead.
- **I-3 done:** `opts.cross_band` (cm, default **0** = rule off, because the depth a teleport
  leaves the player at is a number only you know - not an epsilon). A crossing that FIRES
  arms the band on the side it left the camera on and resets the reach to that frame's depth;
  every later frame deepens the reach to the deepest `|distance|` seen on that side; a
  candidate that comes BACK from the armed side is refused while that reach is under the
  band, reported as `cross_suppressed = "cross_band"` with `cross_reach` beside it. Two
  consequences the plan did not state, both tested:
  - the band is **one-directional**. It blocks the pass back, never a second pass in the
    same direction, so an alternating jitter still fires every other frame and ends as
    `cross_storm`. The band is not a substitute for the storm bound, and the suite asserts
    that.
  - the reach is a MEASUREMENT, so it accumulates even for a portal blocked by arbitration
    (J-3), and it is dropped by `portal_moved`, `reanchor` and `portal.reset_plane` along
    with the rest of the plane half: it is measured against a plane that may have moved.
  - the SIZE of the band matters: bigger than the depth the teleport leaves the player at,
    and that portal is effectively ONE-WAY - the crossing back can never fire until the player
    has first walked that deep away from the plane. `cross_reach` is reported so the depth you
    are actually getting is visible. This is the other reason the default is 0: it is the landing
    depth, and only you know it.
- **I-4 closed by decision (you, batch F):** "camera position is superior. Only camera allows
  us to determine conditions of teleportation." So the seam has ONE position input and every
  crossing verdict is that position's verdict: `opts.player_position` is not coming. The
  reasoning that survives the decision is worth keeping - a second current position would let
  a crossing fire for a body the seam cannot see, and `update_all` reads ONE camera for the
  whole group, so a per-portal player position is a different shape of input, not an option
  line. If in-game the camera ever lags the player, the crossing lags with it, and the lever
  is the caller's `opts.prev_camera` (an EARLIER position, which the state already accepts)
  rather than a second current one.
  Fact that stays true either way: `portal.read_camera()` reads only
  `wl_get_camera_position()` (portal.lua:193-199), so a player who moves while the camera
  does not produces NO crossing event at all - under this decision that is not a bug to fix,
  it is the definition: no camera motion, no teleport.

| 19 | a teleport jumps the camera: the segment prev -> now spans the world | a crossing can fire for EVERY portal whose plane lies between the old and the new camera position, including portals nowhere near either | a teleport invalidates plane state for ALL portals; `step > max_step` means NO crossing that frame (§ J) |
| 20 | two portals are both fullscreen at the same moment | both write their own chain; which image you see is the engine's layer order, not depth | per-frame arbitration: nearest strictly-in-front wins, losers get `set_chain_visible(false)` (§ J) |
| 21 | two portals at nearly the same depth | ownership can flap per frame -> the two images alternate (flicker) | hysteresis on the depth gap; when ambiguous, refuse to teleport (`ambiguous_portal`) |

## J. Two portals on the same screen (the case you described)

**Executed (batch D, 2026-12-11 11:20 +01:00, offline only - no game test):** J-0..J-4 are now in
`portal.update_all`. J-0 was already half done in batch B (the loop re-anchors `prev_camera` every
frame and a step above `max_step` refuses the crossing, `cross_suppressed = "step_span"`); batch D
added `reanchor = true`, which applies the gate to EVERY portal of the group. J-5, what the
destination becomes, stays undecided by your own instruction. Three things the plan did not say came
out of writing the pass:

- **J-1 is two decisions, not one.** Inside the band the picture is still decided - the recorded
  owner draws - and only the teleport is refused for every candidate. Stickiness (J-4) protects the
  picture from flicker; ambiguity refuses a guess about which aperture the player would pass
  through. A frame can have both a winner and an ambiguity.
- **The crossing frame belongs to the portal being crossed**, whatever its coverage measures: on
  that frame the camera is already past its plane, so coverage cannot see it, and a covering portal
  elsewhere would otherwise take the frame on exactly the frame the crossing fires.
- **J-2 is one visibility call, not a write, and only for candidates.** A portal that covers nothing
  draws its own shape, which is what a window is; a portal that has never drawn has no chain to
  hide and reports `hidden = false`.

The live question J-2 still carries: whether `wl_set_object_visible` takes effect in the frame it is
written. If it lands one frame later, a loser can still be seen for that frame, and the arbitration
pass would have to hold its boxes at identity as well.

Scenario as stated: the fullscreen trigger fires, the teleport happens, and another
portal is ALSO fullscreen at that moment, so the image shown comes from the wrong
portal. That is not a trigger bug, it is a missing **ownership** concept: `fills_screen`
is a per-portal condition and has no global meaning.

- **J-0: a player teleport invalidates every portal's plane state, not just the one you
  went through.** The caller keeps ONE `prev_camera` (portal.lua:624) and `plane_state`
  builds the crossing segment from it (main.lua:50). After a -1000 cm jump, the segment
  `prev -> now` crosses the plane of any portal that happens to lie between the two
  positions, and `crossed` becomes true for portals the player never approached.
  **This is the most likely cause of your original "it triggers even if the portal is not
  close enough":** if you were testing while teleporting, the trigger came from the
  teleport segment, not from walking.
  Rule: `step_distance > opts.max_step` (a cm value, e.g. half the portal size) => no
  crossing may fire that frame for ANY portal, and every portal re-anchors its state
  (G-1 generalized: `opts.reanchor = true` for the frame after a player teleport).
- **J-1: who owns the screen.** Per frame, evaluate every portal in the scene and
  pick the winner: coverage holds AND the plane is strictly in front AND `distance` is
  minimal. Ties and near-ties (gap < `opts.arbitrate_band`) => no winner, report
  `ambiguous_portal` and teleport for nothing. Draw order between two UI layers is
  engine-determined and is NOT something to rely on (unverified here: no live tests).
- **J-2: the loser must be told to stop drawing.** `portal.set_chain_visible(prefix,
  false, opts)` exists (portal.lua:409) - one call per loser, cheaper than writing
  `IDENTITY_PARAMS` into every box of the loser's pool, and both are reversible. With
  the pool in place, a loser that becomes the winner again costs no spawns. A portal behind
  the camera is already hidden by the `not_visible` path (portal.lua:593-599); it must
  also never win arbitration.
- **J-3: only the winner's callbacks fire.** `on_fullscreen` / `on_plane_cross` are
  suppressed for a non-active portal, which reports `suppressed_by = "<other portal>"`.
  That is what stops the "second portal is fullscreen too, so teleport again" chain:
  the second portal is not the active one, so it is not a teleport candidate at all.
- **J-4: ownership hysteresis.** The winner is sticky until the depth gap exceeds
  `opts.arbitrate_band`; otherwise two close portals alternate ownership frame by
  frame and the images flicker.
- **J-5 decided and executed (batch F, offline only): the portal MOVES.** "It is better to
  move the portal. Introduce a new argument for offset when conditions are met, then apply that
  offset vector to all portal points. However this functionality must be toggleable in case
  the user will want a one end portal." So: `opts.portal_offset = {x,y,z}` (cm) applied to
  EVERY point prop by `wl_set_object_position`, on the frame whose crossing was ACCEPTED, and
  `opts.move_portal = false` as the switch that keeps a one-end portal while the vector stays
  configured. "When conditions are met" = the accepted crossing, so the move is gated by
  everything that gates the teleport: `cross_mode`, the state (cooldown, `step_span`, `cross_band`,
  `storm`) and ownership (J-1's near tie and J-3's loser never move). Three consequences the
  original note did not state, all tested:
  - **the offset is a VECTOR, not a distance**: translating every point keeps the aperture's
    shape, size and NORMAL and changes only its PLACE, which is what a destination is.
  - **the seam moved the plane, so the seam re-anchors** (G-1 was the caller's rule; here it
    is the seam's own business). Without it the next frame would measure a pre-teleport camera
    against the new plane, and a teleport shorter than `max_step` = 4 x portal_size would fire a
    PHANTOM crossing on the plane that just moved. `portal_moved` must therefore NOT be passed
    by the caller on the frame after a seam move: it costs a second dead frame.
  - the offset is a snapshot taken BEFORE the callbacks run: a caller that negates its OWN vector
    table inside `on_cross` (the round trip: one vector, flipped per pass, which is how a stored
    vector is kept) flips the NEXT frame's move and never this one. Tested, because the caller's
    script does exactly that; without the snapshot the teleport and the portal move would fight
    inside one frame.
  - the move happens AFTER the callbacks and AFTER the solve, so the caller's teleport is
    already issued and the frame still draws the portal the player passed through (the props
    are the solve's INPUT, read at the top of the frame; the box chain is not parented to them,
    so moving points moves nothing that is drawn).
  - the move is a WRITE the seam makes to props the CALLER owns, so it is verified by read-back
    at the float32 floor (`4e-7 x |coordinate|`); a disagreement is reported
    (`portal_move.verified = false`, `max_error` in cm) and never rolled back, because the seam
    cannot undo a move it did not make. A `portal_offset` that is not three finite numbers is
    refused BEFORE any prop is touched.

## E. Files to touch

- **src/main.lua**: `plane_state` extension, new `cross_test`, eps floor constant.
  **Done (batch A)**, together with `tools/build_bundle.lua`'s header line and the
  DOCUMENTATION.md section "Crossing the portal plane".
- **src/portal.lua**: per-portal state, `cross_mode`, edge callbacks, updated
  header doc for the option list and the callbacks. **Done (batches B and C)**, and
  batch E added `cross_band` to the same state entry (`band_side`, `band_reach`) plus
  `cross_front_to_back` in the result. Batch F added `portal.move_points` and, with it,
  the seam's first write to a prop the CALLER owns: `wl_set_object_position` (the
  engine-doc pair `wl_get_object_position` / `wl_set_object_position`, both also taking a
  Vector). Reading the points was always there; writing them is new surface, which is why the
  move is verified by read-back like every other write in this file.
- **src/portal.lua (arbitration)**: ownership is GLOBAL per frame, so a per-portal
  `portal.update` call cannot decide it. Decision: add `portal.update_all({ portals =
  {...} })` that runs the cheap test first (plane + coverage only, no box writes) for
  every candidate, then writes the winner's chain and hides the losers in the SAME frame.
  Doing it after each `portal.update` instead would let both draw for one frame. Cost note:
  one extra projection per extra portal per frame; unchanged for a single portal, so
  `opts.arbitrate` defaults to true only when more than one portal is registered.
  **Done (batch D)** as three halves: `measure_portal` (read and solve, no callback and no write),
  `arbitrate` (nearest candidate, sticky band), `finish_portal` (state rules, edge, then the write -
  or the hide). `crossing_read` is the read-only half of the crossing decision, so arbitration can see
  which portal the player is passing through before it decides who owns the picture; `accept_cross`
  recomputes the same values and advances the state.

- **Open live question**: whether `wl_set_object_visible` (via `set_chain_visible`)
  takes effect in the frame it is written, or only the next one. If it is next-frame,
  arbitration needs the loser's boxes forced to `IDENTITY_PARAMS` as well, so the
  one-frame overlap shows nothing. Cannot be answered offline.
- **tools/build_bundle.lua**: header comment (callback names only; module order
  is unchanged).
- **dist/game_bundle.lua**: rebuild.
- **tests/test_all.lua** + **tests/cases.lua**: new cases (F below).
- **DOCUMENTATION.md**: § 5 options table (`cross_mode`, the new fields, callback
  firing rules), `plane_state` section.
- **DEVELOPER.md**: the "geometry vs seam" split - `cross_test` is pure geometry.
- **README.md**: the in-game snippet and the cross semantics line.
- **TASKS.md / TASKS_DONE.md**, **docs/test_results.txt** (offline record only).
- **In-game prop script**: still needs `WF.portal.update{...}`; when it next
  re-executes the rebuilt bundle, add `cross_mode` if it wants the old trigger.

## F. Offline tests to write (no game needed)

Baseline fact: `plane_state`, `fills_screen`, `on_plane_cross`, `on_fullscreen` and
`prev_camera` have NO offline tests today (grep of tests/test_all.lua finds none). The
crossing path is currently unverified offline, so every item below is new.

**Batch A status:** items 1, 2, 3, 5, 6, 9, 11 are written (8 tests, 44 checks). Item 8
has a documented current-behaviour test instead of a gate: a segment that spans a teleport
still passes geometry and `step` is reported for the caller. Items 4, 7, 10 and 12-21
need the later batches (they require state, callbacks or the arbitration pass).

**Batch B status:** items 6 and 7 became loop tests - the dead-zone push-through fires
from the stored definite side (with `crossed_plane` still false, which is the point), and
"a portal moved between frames" is `portal_moved`, suppressed and re-anchored. Written
beyond the list: cooldown (`cross_cooldown`), the storm bound (`cross_storm`), the step
gate (`step_span` plus `plane_step` on every frame), one state entry per portal
(`layer|prefix`), `reset_plane`, and the ENTER/EXIT fullscreen edges - 7 tests, 36 checks.
What is left is the arbitration pass (batch D): nothing in section C's 20-21 rows is testable
until `portal.update_all` exists.

**Batch C status:** the latch and the commit band, 3 tests, 31 checks. The coverage measurement
is PINNED to an exact number rather than approximated: at 100 cm from the camera with fov 90 on
a 1920x1080 viewport 1 cm of the portal plane is 9.6 px, so a plane-parallel rectangle of half
width `hy` centred at `200r - 250` clips to exactly `r` of the viewport area. That makes the
hysteresis testable frame by frame: ENTER at 1.0, HOLD at 0.997 (where `fills_screen` already
says FALSE - the point of the band), EXIT at 0.99, NO re-entry at 0.998, ENTER at 0.9995. The
commit tests assert every pool box AND the render target read back as `IDENTITY_PARAMS` while
the solve asks for a box that is measurably not identity, then `uncommit` and the write-back.

**Batch D status:** the arbitration pass, 7 tests, 53 checks. Both portals share one fake engine
and are rectangles exactly the frustum size at their own depth, so coverage is 1.0 for both and the
only difference between them is depth: the winner, the loser hidden in the same frame, the near tie
inside `arbitrate_band`, the sticky owner, and J-0 across the whole group. Two things had to be
decided while writing them: a portal that covers nothing is NOT a candidate - a window must keep
drawing its own shape - and the portal being crossed owns the crossing frame even though it cannot
be measured as covering it, because on that frame the camera is already past its plane. A portal
that has never drawn has no chain, so `set_chain_visible` reports false honestly instead of
pretending it hid something.

**Batch E status:** the reverse band, 2 tests, 14 checks. One portal, `cross_mode = "aperture"`
so the coverage test is out of the way and only the plane and the state are exercised: the
forward crossing fires, the crossing back 5 cm past the plane is refused with
`cross_suppressed = "cross_band"` and `cross_reach = 40` beside it, a pass in the SAME
direction is not refused, and coming back from 60 cm deep (band 50) earns the crossing. The
second test pins the default (`cross_band = 0`, the crossing back fires) and shows what an
alternating boundary jitter ends as when the band is off: `cross_storm`, because the storm
bound is the only thing left holding it. Item 16 of this list (three round trips within
1e-6) is NOT in the suite: the round trip is the CALLER's arithmetic, not the seam's -
`portal` does not teleport and does not keep the caller's offset, so a test for it would
test the test. Item 17 (`opts.player_position`) is unimplemented, on purpose: see § I-4.

**Batch F status:** the portal travels, 6 tests, 57 checks. One portal with a 40x30 aperture
crossed at 100 cm of offset proves the four props land on the new plane, that the frame AFTER
a move has no segment (`plane_step` nil, `crossed` false) because the seam re-anchored itself,
and that `plane_distance` is then measured against the plane where the props ARE. A rect lying
ALONG the view axis (so the crossing frame is still drawable, which a head-on portal is not)
compares the written box params with the travel on and off: identical, so the move never
replaces the solve. Two portals in one group with the offset given at GROUP level: the portal
being passed through travels, the loser does not, `update_all` reports `moved = { "A" }`, and
the travelling happens on a frame the solver answers `not_visible` for - a teleport is not a
draw. Then the three honesty paths: a fake setter that ignores the write gives `verified = false`
with `max_error = 100` and the props unmoved, the same crossing with `verify = false` answers
`checked = false` with neither `verified` nor `max_error`, and `portal_offset = { x = 100 }` (no
y, no z) writes nothing, says `portal_move_error = "invalid_offset"` on EVERY frame while the
option stays broken, and does not re-anchor. And the snapshot test: the caller negates its OWN
vector table inside `on_cross` (the round trip, the pattern § I-2 recommends), the frame still
applies the vector it was called with, the NEXT frame applies the negated one, and the four points
land back within 1e-12 of where they started - the two tests that could have fought each other
inside one frame. Item 12
of this list (a portal that follows the player every frame) is now the NORMAL case rather than
a corner: the seam re-anchors on the frame it moves, so `crossed` cannot be true on the next
frame; the standalone test for it is still not written, and the live question that decides
how much of a lag it costs is § D's, below.
2. cross through the polygon, camera facing it, far away -> fires with
   `inside = true`, `coverage.covers_viewport = false` (so strict mode does NOT
   fire; assert the mode difference explicitly).
3. cross through the polygon close enough to cover the viewport -> fires in
   strict mode.
4. `hit_pulled_back`: assert the coverage projection is not degenerate at a
   portal 1 cm from the camera.
5. roll the camera 45 deg, portal covers the screen -> `coverage` true
   (the screen-height heuristic would be false here).
6. stall inside `eps` for 3 frames then push through -> fires once.
7. portal points moved 10 cm between frames, camera still -> `crossed` false,
   `plane_moved` reported.
8. camera looking away, sign flip -> no strict crossing.
9. jitter: camera fixed at coordinate 1e5, 20 frames, tiny portal -> zero
   crossings (the eps floor).
10. two portals with different prefixes, distinct state; overlapping case.
11. first frame `prev_camera` nil -> no crossing, `plane_state` fields present.
12. portal follows the player (points moved with the camera every frame) -> `on_plane` true
    every frame and `crossed` never true; with `portal_moved = true` the state re-anchors and
    the next REAL step fires exactly once.
13. destination portal spawned fresh -> no crossing on its first frame.
14. storm bound: 20 teleports in one frame -> `cross_storm` in the result, at most N fired.
15. COMMITTED chain: `IDENTITY_PARAMS` in every pool box, image fills the viewport, and
    `main.reconstruct` area equals the viewport area (no sliver).
16. reverse crossing: three forward/back round trips leave the player within 1e-6 of the
    start (the drift test for I-2).
17. `opts.player_position` given with a fixed camera -> crossings track the PLAYER, the
    coverage test uses the CAMERA.
18. teleport segment: `prev_camera` 1000 cm from the camera, a portal's plane lies between
    them but the portal is 50 m from both -> no crossing fires (the J-0 rule).
19. two portals both fullscreen, one nearer -> only the nearer reports `active = true`; the
    other reports `suppressed_by` and its chain is hidden; no second teleport.
20. portal behind the camera -> chain hidden by the `not_visible` path, and it never wins
    arbitration even when the other portal is degenerate.
21. two portals 2 cm apart in depth with camera jitter -> ownership stays sticky
    (`arbitrate_band`), and with `arbitrate_band = 0` the result says `ambiguous_portal`
    and no teleport candidate is returned.
