# Portal Frames — user documentation (portal builders)

For developers of the library itself, see `DEVELOPER.md`. The `README.md` keeps
the quick algorithm summary and the test status.

---

## 1. What this project does

A portal in the game is built from a UI stack:

- a **UI Render Target** prop fills the whole screen with the image of a second
  camera (the portal camera). Setting up that camera and what it renders is
  **out of scope** here.
- If the render target is left on the screen, it is a full-screen rectangle —
  not a portal. To get the portal illusion, the render target must show **only
  inside the screen projection of the portal frame** (the flat 3D polygon where
  the portal opening is).

The trick is the UI **Vertical Box**: a box renders only the area of its layout
rect; everything outside is clipped and children outside it do not show. So a
chain of nested Vertical Boxes shows only the **intersection** of their areas.

A convex polygon on the screen is exactly the intersection of half-planes of
its edges. A pair of non-parallel half-plane bands (a "strip") intersects in a
**parallelogram**. This project:

1. projects the portal polygon (N ≥ 3 coplanar points in 3D) to screen pixels,
   clipping it to the viewport;
2. decomposes the screen polygon into a small set of parallelograms, one per
   UI Vertical Box, so that the intersection of all parallelograms **equals**
   the polygon (screen border edges are already clipped by the screen);
3. converts each parallelogram into the 7 transform options
   (`XScale, YScale, XShear, YShear, RotationOffset, XPositionOffset,
   YPositionOffset`) of the box **relative to its parent**;
4. places the UI Render Target under the deepest box, with the exact inverse of
   the whole parent chain, so the content image lands where it would be with no
   parents. Each box cuts it; only the fragment inside the portal polygon stays
   visible.

Every result is verified: the options are written to the game, read back, and
the frame intersection is recomputed from the decoded options and compared with
the reference polygon (tolerance 1e-3 px).

```
Portal UI Layer (UILayer)
 └─ PRJ_1 (UIVerticalBox)     shows parallelogram 1
     └─ PRJ_2 (UIVerticalBox) shows parallelogram 2
         └─ …
             └─ PRJ_IMG (UIRenderTarget)   the content image, cut by every box
```

![Frame construction: 3D frame → strips → parallelograms (panel 1: the camera
looks at the flat frame; panel 2: screen strips; panel 3: two nested boxes)](docs/frame_schema.svg)

The number of boxes is decided by the shape, not by you: a rectangle inside the
screen needs 1 box, a generic perspective quad 2, a 12-gon at most 6, a portal
covering the whole screen 0.

---

## 2. Coordinates and transform order

| space | axes | units |
|---|---|---|
| world | Unreal Engine: X forward, Y right, Z up (left-handed) | cm |
| view | camera at origin, x right, y up, z = depth | cm |
| clip | homogeneous `(X, Y, Z, W)`, visible: `−W ≤ X,Y ≤ W`, `Z ≥ −W` | — |
| screen | top-left pixel corner, x right, y down | px |
| UI layout | a box filling the layer measures `screen / ui_scale` | layout units |

Camera orientation can be given as `rotation = {pitch, yaw, roll}` (degrees) or
as `forward` (+ optional `up`). `wl_get_camera_rotation()` returns
`(roll, pitch, yaw)` in `(x, y, z)` — verified live; `portal.read_camera` converts it.

**A box's transform** (UMG `FWidgetTransform`, in this order): Scale → Shear →
Rotation → Translation, about the render pivot `p` (default: the rect center):

```
G(c) = base.xy + p + T + M·(c − p)
M    = R(RotationOffset) · Sh(XShear, YShear) · S(XScale, YScale)
```

**Nesting:** the absolute screen transform of box *k* is
`A_k = root ∘ G_1 ∘ … ∘ G_k`, where `root` maps UI layout units to screen
(`ui_scale`; identity at scale 1). Each box stores only its **relative**
transform `G_k = A_(k−1)⁻¹ ∘ A_k`. Writing absolute values into a child is
wrong; the tests check that it fails.

---

## 3. End-to-end walkthrough: building a portal

### Step 1 — install the bundle

`dist/game_bundle.lua` is one chunk containing all modules (the game Lua has no
`require`). Rebuild it from the project root with `lua tools/build_bundle.lua`
when the sources change; it defines the global table `WF`.

Execute the bundle **once** in the game, for example as the `Code` of a Lua
prop. After that `WF` is available in every script (the game's Lua context is
shared by all scripts).

**Renamed 2026-12-10:** the per-frame call used to be `WF.main.run_in_game{…}`. It
is `WF.portal.update{…}` now, and everything that touches the game lives under
`WF.portal` (`update`, `apply`, `restore_image`, `remove_chain`, `set_chain_visible`,
…); `WF.main` is pure geometry (`solve`, `reconstruct`, `restore_image`,
`validate_result`, `plane_state`). No alias is shipped: change your prop script in
the same step in which you re-execute the rebuilt bundle.

### Step 2 — place the portal points

Create props that mark the corners of the portal opening, named:

```
point_001, point_002, point_003, …
```

Any number ≥ 3, in any order, in one plane, forming a convex polygon. The
bundle finds `point_001`, `point_002`, … automatically, as long as the names
exist; adding or deleting point objects changes the portal shape and the box
chain grows or shrinks to match. If you prefer other names, pass
`point_names = {...}`, `point_prefix = "…"`, and optionally `points_parent`
(search the points only below that object).

### Step 3 — run the solver every frame

```lua
local r = WF.portal.update{
  layer  = "Portal UI Layer",   -- this portal's UI layer (name)
  prefix = "PRJ_",             -- box and render-target names below that layer
}
-- portal.update is meant to run EVERY frame: do not print every frame, it floods
-- the log. Print only in testing, or when something changes, e.g.
-- if r.status ~= last_status then print(r.status, r.code, r.message) last_status = r.status end
if r.status ~= last_status then print(r.status, r.code, r.message, #(r.point_names or {}), r.vertex_count, r.frame_count) last_status = r.status end
```

`portal.update` reads the camera (`wl_get_camera_position` /
`wl_get_camera_rotation`) and the screen size, finds the points, solves, and
writes the UI:

- the UI **layer** is found by name, or spawned as a `UILayer` when missing;
- boxes `PRJ_1 … PRJ_N` and the render target `PRJ_IMG` are created below the
  layer, parented into the chain, aligned `Fill` (integers 3), and each box's
  7 transform options are written and **read back** for verification;
- a newly spawned `UIRenderTarget` gets `RenderWidth`/`RenderHeight` = screen
  size immediately (in layout units, screen / ui_scale); they are rewritten
  only when the value changes;
- the render target content is the exact inverse of the parent chain, so it
  renders as a plain full-screen layer in screen space.

The default projection is `{ type = "perspective", fov_deg = 90, near = 0.01 }`
— pass `projection = {...}` to change it (see § 4).

### Step 4 — connect the render target

The bundle only positions `PRJ_IMG`; the content is yours. Set the
`ReferenceCamera` option of `PRJ_IMG` to the portal camera by hand in the game
(the bundle never writes `ReferenceCamera` or `URL` — they are protected
options). Color is left at the default white unless you pass
`color = {r, g, b, a}`.

### Step 5 — check the result

The result table tells everything:

```
r.status          "ok" or "error"
r.vertex_count    vertices of the clipped screen polygon (3..10)
r.frame_count     boxes used
r.fills_screen    true when the portal image covers the whole screen
r.cover_ratio     the clipped aperture over the viewport area: what the latch tests (§ 4)
r.behind_camera   points behind the camera (all → the chain is hidden)
r.crossed_plane   the camera changed side of the portal plane since the last frame
r.cross_fired     portal.update accepted a crossing (the fields are § 5)
r.cross_front_to_back  which way the segment passed the plane, on a frame whose segment
                  crossed it (nil otherwise) - the direction, reported and never filtered
r.cross_reach     cm: how deep the camera got on the side a fire left it on, reported when
                  the reverse band refused the crossing (see § 5)
r.portal_move     the portal travelled this frame: { points, offset, verified, max_error } (§ 5)
r.portal_reanchored  the SEAM moved the plane, so the crossing state re-anchored on the spot
r.portal_move_error  the offset was refused and no prop was touched
r.fullscreen_committed  the latch is closed, so the chain is held at identity (§ 4)
r.committed_boxes  pool boxes written with IDENTITY_PARAMS this frame
r.covers_screen   this portal covers the whole screen from the CURRENT camera and is in front
r.owns_screen     this portal may draw and fire (see § 4, "Which portal owns the screen")
r.depth           |distance| to the plane, in cm - what arbitration compares
r.suppressed_by   the name of the portal that took the frame, when this one was blocked
r.verification    max_vertex_distance, areas (self-check, px / px²)
```

Example output of the offline test tool for the `diamond_8` scene (a diamond
bigger than the screen, clipped to 8 vertices by the four borders):

```
case diamond_8
status ok
vertices 8 (clipped 8), frames 1, points behind camera 0, planes cut: left, right, bottom, top
polygon (px): (0.000, 400.000) (400.000, 0.000) (1520.000, 0.000) (1920.000, 400.000)
            (1920.000, 680.000) (1520.000, 1080.000) (400.000, 1080.000) (0.000, 680.000)
verification: max vertex distance 4.55e-013 px, area 1753600.000 vs 1753600.000 px^2
frame 1 (relative):  XScale=0.810227  YScale=1.440403  XShear=0.000000  YShear=0.000000
                     RotationOffset=45.000000  XPositionOffset=0.000000  YPositionOffset=-0.000000
content image (relative):  XScale=0.964237  YScale=0.964237  XShear=15.642246  YShear=15.642246
                     RotationOffset=-45.000000  XPositionOffset=-0.000000  YPositionOffset=-0.000000
```

![diamond_8: a diamond clipped to 8 vertices, one frame](examples/diamond_8.svg)

One box suffices here: the diamond is a parallelogram.

### Step 6 — clean up

```lua
WF.portal.remove_chain("PRJ_", { layer = "Portal UI Layer", remove_layer = false })
```

Deletes the boxes and the render target below the layer; the layer stays unless
`remove_layer = true`. If the layer is deleted by other means, the next
`portal.update` spawns the layer and the whole chain again.

### Known in-game constraints

- **Spawn quota:** the game spawns about 3 new props per executed chunk. If the
  result code is `spawn_quota`, run the same call again in the next frame;
  existing objects are reused. A first run with many points may need a few
  frames: a portal of N points creates N + 4 boxes plus the render target, so the
  pool fills over about `ceil((N + 5) / 3)` frames (3 frames for 4 points). The
  portal already works during those frames — the render target hangs under the
  deepest box that exists.
- **Box pool:** the boxes a point array can ever need are created once and never
  deleted while the camera moves. A frame that needs fewer of them writes the
  identity transform into the spares (a box with identity options under Fill
  alignment fills its parent, so it cuts nothing); the render target stays under
  the deepest pool box, whose accumulated transform equals the deepest used
  box's. Steady-state cost is one write set per **used** box and none per spare.
  Boxes disappear only when the point count shrinks or you call `remove_chain`.
- **Near plane:** the default near plane is **0.01 cm**, not the renderer's
  10 cm. The portal is a UI cut-out, not geometry clipped by the renderer, so
  everything in front of the eye must be visible. With `near = 10` a camera a
  few cm from the portal plane lost most of the cut (a small triangle instead of
  the rest of the screen). If you pass your own projection, do not set
  `near = 10`.
- **UI scale:** boxes measure layout units = screen / ui_scale; `portal`
  reads `wl_get_ui_scale()` and fills `root`/`base` automatically. Non-integer
  scale is fine.
- **Game function errors:** an error raised by a `wl_*` function is caught by
  `portal.update` and returned as `engine_error` with the original message; your
  script is not interrupted.

---

## 4. Usage examples

The `examples/` folder holds a picture for every scene below: the screen, the
projected polygon (red fill), each frame parallelogram (dashed, labeled), and
the intersection recomputed from the solved options. In the schema picture
above, panel B is exactly the `corner_triangle` scene.

### Full-screen portal from 4 points (the minimal call)

```lua
WF.portal.update{ layer = "Portal UI Layer", prefix = "PRJ_" }
```

### A tilted quad (2 boxes)

Scene `tilted_inside` (camera at origin looking along +X, fov 90, roll 10; the
quad is tilted in depth). The clipped polygon stays a quadrilateral, and the
solver needs 2 boxes:

```
vertices 4, frames 2
polygon (px): (1148.850, 325.341) (1159.468, 589.594) (701.381, 731.823) (651.898, 436.250)
frame 1 (relative): XScale=0.159876 YScale=0.473314 XShear=5.139924 YShear=5.139924 RotationOffset=82.558944
frame 2 (relative): XScale=0.995901 YScale=1.014520 XShear=5.786391 YShear=5.786391 RotationOffset=171.784992
```

![tilted_inside: a tilted quadrilateral, two frames](examples/tilted_inside.svg)

The same call in the game: 4 points get a pool of 8 boxes, created once; this
frame uses 2 of them and the other 6 hold the identity transform, so they cut
nothing. Between frames only the option values of the used boxes change.

### Portal covering the whole screen (0 boxes)

When the portal polygon covers the whole viewport, all four border edges are
skipped (the screen clips them), so **no boxes are needed**:
`frame_count = 0`, `fills_screen = true`. The render target stays a plain
full-screen layer. The fixed pool stays in place with unused boxes at identity.
Read `fullscreen_enter`, `fullscreen_exit` and `fullscreen_committed` on the
result to follow the rendering state. Only an accepted crossing should swap areas.

![covering_screen: the polygon covers the viewport, 0 boxes](examples/covering_screen.svg)

### Polygon clipped to a screen corner (3 vertices)

Scene `corner_triangle` — a diamond whose corner sits at the screen corner, cut
by the left and top borders:

```
vertices 3 (clipped 5), planes cut: left, top
polygon (px): (200.000, 0.000) (0.000, 200.000) (0.000, 0.000)
frame 1 (relative): XScale=0.075740 YScale=0.269299 RotationOffset=-135.000000
                    XPositionOffset=-911.414214 YPositionOffset=-491.414214
```

![corner_triangle: triangle at the screen corner, one strip (panel B of the schema)](examples/corner_triangle.svg)

### Points behind the camera

- **Partially behind** (`near_plane_wall`: 2 of 4 points behind the camera,
  camera a few cm from the portal plane): the near plane cuts the polygon; the
  result is 6 vertices and 2 boxes. The cut edge is a real geometric clip in
  clip space, not a clamp.
- **All behind** (`floor_behind_camera` keeps points in front; the pure
  behind case): `portal.update` returns `not_visible` with
  `behind_camera = N` and hides the whole chain
  (`wl_set_object_visibility(PRJ_1, false, true)`), so no stale picture is
  left. Use `keep_visible_behind = true` to keep the last shape visible, and
  `on_behind = function(result) … end` for a callback.

![near_plane_wall: the near plane cuts the polygon at x = 480 px](examples/near_plane_wall.svg)
![floor_behind_camera: camera inside the plane region, points behind it](examples/floor_behind_camera.svg)

### Stationary portal (v5)

Use this setup when the frame stays in place and two environments exchange
positions. The player and camera keep their world positions during the swap.
Load the rebuilt bundle once. If you already run `portalUpdate_v5.lua`, it
performs this update for you. Running both scripts would sample the same frame twice.

**Scene setup.** The v5 game script looks for eight ordered points named
`circle_point_0` through `circle_point_7`, two area roots named `Source` and
`Destination`, and a `Destination Offset` prop under the script holder's parent.
Keep the frame and its points outside the moving roots. Set the prop's string
options `ValueX`, `ValueY` and `ValueZ` to the initial destination position
minus the source position in centimetres.

**Integrating your own script.** Supply a `swap_areas()` function that moves
Source by the stored offset and Destination by its negative, then negates the
stored offset for the return trip. Return true once both moves and the offset
update succeed. Restore the original values if an operation fails.

```lua
local function update_stationary(swap_areas)
  local layer, prefix = "Portal UI Layer", "PRJ_"
  local points = {}
  for i = 0, 7 do points[i + 1] = "circle_point_" .. i end
  return WF.portal.update{
    layer = layer, prefix = prefix, point_names = points,
    cross_mode = "aperture", fixed_plane_sync = true,
    cross_frames = 0, cross_cooldown = 0, cross_band = 0,
    cross_window = 1, cross_limit = 1,
    on_cross = function(cross)
      if swap_areas() then
        WF.portal.uncommit(prefix, { layer = layer })
      end
    end,
  }
end

return update_stationary(swap_areas)
```

Leave out `portal_offset` and `on_plane_cross` so the swap can run before
the UI solve. Keep the same layer and prefix across frames. The older
`examples/crossing_area_swap.lua` uses a separate rearming scheme. When
adapting it, remove its moved flag and rearming guard. The fixed frame needs
continuous camera history to recognize an immediate reversal.

**Check the result in game**

| Test | Expected view |
|---|---|
| Approach the opening and stop just short | The desert stays active even if the portal fills the screen. |
| Walk around the frame with the camera outside the opening | The desert stays active. |
| Rotate the camera through the opening while standing still | The dungeon becomes active. The character remains visible through the opening in the desert. |
| Let the camera spring back through the opening after a rear approach | The same switch is correct. The character can follow without a second swap. |
| Pause on the plane, then back away to the starting side | No swap. Continuing through to the opposite side instead should swap once. |
| Cross and immediately reverse through the opening | One swap per crossing returns the view to the starting area. |

For a missed swap, check `result.cross_suppressed` first. A large camera jump
can still exceed `max_step`. If `cross_fired` is true, check the area names,
offset and move results. In the v5 game script, inspect `CIRCLE_PORTAL_HISTORY`
for up to 90 relevant samples. Set `LOG_EVENTS = false` to silence event logs.

### Crossing the portal plane

The plane check answers "the camera changed side". The plane is **infinite**, so that
alone also fires when you walk past the *side* of a portal. `WF.main.cross_test` adds
the two tests that decide whether the camera passed through the **aperture**, and
`WF.portal.update` calls it for you: the callback the loop gives you is `on_cross`.

```lua
local function frame()
  return WF.portal.update{
    layer = "Portal UI Layer", prefix = "PRJ_",
    on_cross = function(cross)                      -- aperture + coverage, filtered by state
      if cross.hit_margin > 30 then teleport_player() end   -- the PLAYER fits through
    end,
  }
end
```

To decide it yourself — your own previous position, a portal the loop does not manage —
call the geometry directly:

```lua
local names = { "point_001", "point_002", "point_003", "point_004" }
local prev = nil
local function frame()
  local pts = WF.portal.read_points(names)                 -- { {x,y,z}, ... } in cm
  local cam = WF.portal.read_camera()
  local x = WF.main.cross_test(pts, cam, prev,
    { type = "perspective", fov_deg = 90, near = 0.01 }, { width = 1920, height = 1080 })
  prev = cam.position
  if x and x.verdict then teleport_player() end            -- the seamless pass
  return WF.portal.update{ layer = "Portal UI Layer", prefix = "PRJ_" }
end
```

```
x.crossed        the segment changed side (|distance| > eps at both ends)
x.distance       signed distance camera -> portal plane, cm
x.eps            max(PLANE_EPS * portal size, FLOAT_EPS * |camera coordinate|)
                 the second term is the single-precision resolution of the position the
                 engine hands us; without it a camera standing still near 1e5 cm flaps
                 sides every frame
x.on_plane       |distance| < eps: no definite side this frame
x.step           |camera - prev| in cm; a player teleport shows up here (a segment that
                 spans a teleport must not be read as a walking crossing)
x.hit, x.t       where the segment crosses the plane, and its parameter. Present whenever
                 the SEGMENT crosses, so also inside the dead zone
x.inside         the hit point lies inside the aperture
x.hit_margin     its clearance from the nearest edge in cm, NEGATIVE outside: you can require
                 the PLAYER to fit through, not just the point
x.front_to_back  the direction of the pass; which side is "front" is your convention, because
                 the normal follows the point order
x.coverage       at a camera 25% of the portal size BEFORE the crossing point (main.COVER_BACK,
                 or opts.cover_back): does the projected aperture already cover the whole
                 viewport (covers_viewport), and the screen centre (center_inside)?
x.verdict        crossed AND inside AND covers_viewport
x.coverage_error "not_visible" when that sample camera sees no aperture at all (looking
                 away, or the portal behind the camera)
```

`WF.main.plane_state(points, cam_pos, prev_pos)` returns the same fields up to
`front_to_back` without the aperture tests.

**What the loop does with it.** `portal.update` keeps its own state per portal (keyed
`layer .. "|" .. prefix`, the same key the box cache uses) and fires `on_cross` for one
accepted crossing per pass:

- `cross_mode` picks the geometry: `"aperture+cover"` is the default, `"aperture"` drops
  the coverage test, `"plane"` is the old sign-change trigger.
- The stored **definite side** replaces this frame's sign pair: a camera that stalls inside
  the dead zone and then pushes through fires, with `cross_candidate` true while
  `crossed_plane` stays false. `x.verdict` is not what the loop tests, for this reason.
- A candidate can be refused, and `cross_suppressed` says why: `"portal_moved"` (the frame
  in which you moved the point props: the stored camera and side are dropped and re-anchored),
  `"cooldown"` (`cross_cooldown` frames after a fire), `"step_span"` (the step exceeded
  `max_step`, default 4 × portal size — a segment that spans a teleport is not a walk),
  `"cross_band"` (a crossing BACK over the same plane, inside `cross_band` of it), `"storm"`
  (more than `cross_limit` accepted crossings inside `cross_window` frames, which also sets
  `cross_storm`).
- `cross_band` is the lever for the jitter you get standing at the boundary after a teleport. The
  crossing that FIRES arms it on the side it left the camera on and resets the reach to that frame's
  depth; later frames deepen the reach to the DEEPEST `|distance|` seen on that side; a crossing
  coming BACK from that side is refused while the reach is under the band, with `cross_reach` telling
  you the depth you reached. It blocks ONE direction only - a second pass the SAME way is never
  blocked - so with the band off an alternating jitter keeps firing until the storm bound stops it.
  And if the band is bigger than the depth your teleport leaves the player at, that portal is
  effectively ONE-WAY. `portal.reset_plane`, `portal_moved` and `reanchor` drop the band with the
  rest of the plane state.
- `cross_front_to_back` says which way the segment passed the plane. The plane test stays
  symmetric — `portal` never filters a direction — so the caller can map forward to side B
  and backward to side A. The reverse teleport should then be the NEGATED offset the caller
  stored for the forward one, not a fresh computation: recomputing it while the portal has
  also moved drifts the player a little each round trip.
- The portal can TRAVEL. `portal_offset = {x, y, z}` (cm) is added to the position of every
  point prop on the frame whose crossing was ACCEPTED, and the result answers `portal_move =
  { points, offset, verified, max_error }`. That is the destination decided: the portal moves,
  nothing is spawned per teleport. The offset is a WORLD vector, so the aperture keeps its shape,
  size and normal and only its place changes - which is why it is a vector and not a distance.
  The move is gated by everything that gates the teleport, so a portal that lost the frame, a
  candidate refused by a near tie, and a crossing the state suppressed all leave the props alone;
  it runs AFTER the callbacks, so the caller has teleported the player before the props jump, and
  after the solve, so the frame still draws the portal you passed through. `move_portal = false`
  is the switch: the vector stays configured, the portal stays where it is, and it is a ONE-END
  portal. Because the SEAM moved the plane it re-anchors the crossing state itself
  (`portal_reanchored = true`) - the next frame has no segment and cannot fire, so do NOT also
  pass `portal_moved = true` on it, and the reverse band restarts at the destination. The write
  is read back at the single-precision floor: `verified = false` with `max_error` in cm means
  the engine did not give the position back, and the move is reported, never rolled back. With
  `verify = false` nothing is read back, and `portal_move` carries `checked = false` in place of
  `verified`. A
  `portal_offset` that is not three finite numbers is refused before any prop is touched
  (`portal_move_error = "invalid_offset"`). The vector is the one the frame was CALLED with: a
  caller that negates its own table inside `on_cross` (the round-trip pattern) flips the NEXT
  frame's move, never this one, and the error is reported on every frame while the option stays
  broken. The cost is one write and one read-back per point, on the crossing frame only, and no
  prop spawn at all.
- `prev_camera` is now an OVERRIDE of what the loop remembers; `portal.reset_plane(prefix)`
  drops the state, and the frame after it cannot fire — that is the price of re-anchoring.
- The loop reports fullscreen edges as result fields. The legacy
  `on_fullscreen` and `on_fullscreen_exit` options are ignored.
- A projection failure can still carry a valid crossing. Check `cross_fired`
  before retrying any game action.

What the exact test catches that "top and bottom of the portal are about the height of the
screen" does not:

- a 10 cm wide, 20 m tall strip has the height of the screen and covers none of its sides —
  `inside` is true, `center_inside` is true, `covers_viewport` is false, so no teleport;
- camera roll: containment is exact under roll, a height comparison is not.

The sample is placed **before** the crossing point, never on the plane: on the plane the
projection is degenerate, and the crossing frame is usually an edge-on sliver — which is
why the loop measures crossing geometry before solving the UI.

### Fullscreen: the commit band

`main.solve` reports coverage as a number next to the boolean: `cover_ratio` is the clipped
aperture's area over the viewport area (`cover_area` is that area in px²).

The latch ENTERS at `cover_enter = 0.999` and EXITS at `cover_exit = 0.995`. Two thresholds
because one is what flickers: `fills_screen` allows a relative area error of
`FULLSCREEN_TOL = 1e-6`, one hair, and a camera walking near the aperture edge crosses that
hair every frame. With `cover_exit` below `cover_enter`, a measurement between the two
changes nothing. Keep `cover_exit` below `cover_enter` or the band closes and the latch
flaps again.

While the latch is closed the chain is **COMMITTED**: every box of the pool holds
`portal.IDENTITY_PARAMS`, and so does the render target, so the intersection of the chain
is exactly the viewport rect, the image fills it, and no sliver of the real world is
possible at either edge of the illusion. What the frame solved is NOT written, but it is
still measured — the measurement is what decides the EXIT edge. The cost is writes, not
spawns, because the pool already exists; `committed_boxes` counts the boxes written.

- `portal.commit_chain(prefix, opts, pool)` does those writes for your own chain. Pass
  `pool = portal.pool_for_points(#points)`; without it the cached chain's pool is used,
  and with no cache either it answers `missing_chain` instead of writing anything.
- `portal.uncommit(prefix, opts)` clears the latch and requests the solved shape
  on the next successful apply. With early dispatch this can happen in the same
  update. A later coverage measurement can commit the chain again.
- `commit_fullscreen = false` keeps the edges and the fields but writes the solved shape
  every frame, which brings the edge sliver back.
- A COMMITTED chain is NOT hidden by a frame in which all points are behind the camera: an
  identity chain has no stale picture, it IS the illusion. `on_behind` still fires, and
  `result.behind` is still true, so your code can see what happened.
- A committed frame reports `pool_size` like any other, and `fullscreen_committed` even on
  an error frame, whose coverage was not measurable.

### Several portals

Each portal gets its own UI layer and its own point parent:

```lua
WF.portal.update{ layer = "Portal A", prefix = "PRJ_", points_parent = "Portal A points" }
WF.portal.update{ layer = "Portal B", prefix = "PRJ_", points_parent = "Portal B points" }
```

Names are looked up only **below** each layer (`wl_get_object_below`), so the
same `prefix` can be reused; each portal's chain grows and shrinks
independently.

### Which portal owns the screen (several portals, one frame)

Two portals that both cover the screen cannot both answer for it: the picture you see is one of
them, and the teleport you fire may be for the other. A single `portal.update` call cannot decide
that, because it only ever sees one portal, so `portal.update_all` measures every portal first and
decides before anything is drawn:

```lua
local frame = WF.portal.update_all{
  portals = {
    { layer = "Portal A", prefix = "PA_", name = "A", on_cross = function(c) teleport("A", c) end },
    { layer = "Portal B", prefix = "PB_", name = "B", on_cross = function(c) teleport("B", c) end },
  },
  arbitrate_band = 20,            -- cm
  group = "hall",                 -- the ownership record, so two groups cannot answer for each other
}
print(frame.winner, frame.ambiguous, frame.hidden_by[1])
```

The rules:

- Only a portal that covers the whole screen **from the current camera** and is **strictly in
  front of it** can own the frame. A portal behind the eye is never a candidate, even when its
  plane is nearer, so a pass cannot be answered for by a portal the player has already left.
- A portal that covers nothing is not a candidate: it draws its own shape, which is what a window
  is, and it is never hidden.
- Among candidates the nearest one wins, and ownership is **sticky**: another portal takes over only
  when it is nearer by more than `arbitrate_band`, so two portals at nearly the same depth do not
  alternate every frame.
- When two candidates are inside the band the picture is still decided (the recorded owner draws),
  but the teleport is refused for all of them and every candidate reports `ambiguous_portal = true`,
  because nobody can know which aperture the player would pass through.
- Only the winner's callbacks run. A loser reports `suppressed_by` and is hidden in the same frame
  with one visibility call, which is cheaper than writing identity into every box of its pool; its
  edge is still computed, so its latch does not get stuck.
- The portal the player is passing through owns that frame whatever its coverage measures: on the
  crossing frame the camera is already past its plane, so coverage cannot see it, and that is the
  frame where the wrong image would otherwise be shown.
- A player teleport invalidates the memory of every portal in the group: pass `reanchor = true` on
  the frame after it, otherwise one segment that spans the jump can be read as a crossing by
  several portals at once.

The cost is one extra projection per extra portal per frame, not one extra spawn. The camera and
the viewport are read once for the whole group, and any option not given per portal is inherited
from the outer table. `arbitrate = false` keeps the old behaviour: nobody is hidden and every
portal fires, so the engine's drawing order decides.

What still needs a live check: whether `wl_set_object_visible` takes effect in the frame it is
written. If it lands one frame later, a loser can still be seen for that frame, and the arbitration
pass would have to hold its boxes at identity as well.

### Hand-built hierarchy: restoring the content image

For boxes built by hand (not by `portal.update`), compute the inverse chain from
the boxes' **current options** in the game:

```lua
WF.portal.restore_image{
  boxes = { "Box A", "Box B" },   -- outermost first, found below opts.layer
  image = "Picture",             -- a UIRenderTarget; spawned if missing
  image_options = { string = { Image = "..." } },  -- extra options, color etc.
}
```

The math: `G_img = A_parent⁻¹ ∘ target`. The whole affine chain is inverted,
not each option on its own — inverting options separately misplaces the image
by tens to hundreds of pixels (a parent scale of 2 makes the image offset of
100 become −50, rotation and shear do not commute with scale).
`image_rect = {x, y, w, h}` places the image on a part of the screen instead of
the full viewport.

### Pure geometry, without the UI

```lua
local r = WF.main.solve{
  points     = { {x=945.98, y=-330.79, z=311.66}, {x=954.08, y=-470.23, z=452.34},
                 {x=848.37, y=-456.12, z=193.06}, {x=856.28, y=-595.48, z=333.82} },
  camera     = { position = {x=811.854, y=-437.304, z=387.384},
                 rotation = { pitch = -31.363, yaw = -18.911, roll = 0 } },
  projection = { type = "perspective", fov_deg = 90, near = 0.01 },
  viewport   = { width = 1920, height = 1080 },
}
-- r.frames[i].params — 7 options for box i; r.image.params — for the render target
```

`WF.main.reconstruct(r)` recomputes the visible region (engine emulation) from
the options; `WF.main.restore_image(parent_params, {width=1920, height=1080})`
is the pure-math version of the image restore.

### Calibrated projection (`fov_y_deg`)

The default vertical fov follows from the aspect ratio. If the game's screen law
is calibrated (measured px-per-ndc), express it as `fov_x` / `fov_y` and pass
both:

```lua
projection = { type = "perspective", fov_deg = fov_x, fov_y_deg = fov_y, near = 10 }
```

Scene `notes_7g_octagon` reproduces a live-recorded 8-vertex scene to within
0.1 px with exactly this. Orthographic:

```lua
projection = { type = "orthographic", width = 400, near = 0 }
```

![orthographic: 4 vertices, one frame](examples/orthographic.svg)

Scene `notes_7g_octagon` reproduces a live-recorded 8-vertex scene to within
0.1 px with exactly this (2 frames):

![notes_7g_octagon: live-recorded octagon, 2 frames](examples/notes_7g_octagon.svg)

### Tuning options

```lua
options = {
  margin = 4,              -- px, distance of parallelogram loose sides from the polygon
  pairing = "best",        -- "best": fewest frames, widest smallest angle (exhaustive ≤ 12 strips)
                           -- "adjacent": pair edges in polygon order
  skip_border_edges = true,-- screen-clipped edges get no strip (default true)
  model = {
    mode = "auto",         -- "auto" | "optimal" | "rotation" | "shear" (see DEVELOPER.md)
    pivot = {x=0.5, y=0.5}, base = {x,y,w,h}, image_base = {...}, root = affine,
    max_shear_deg = 89, scale_min = 1e-4, scale_max = 1e4,
    image_rect = nil,      -- {x,y,w,h}: image region on the screen
  },
}
```

`verify = false` skips the read-back check (writes faster, no verification).

---

## 5. All `portal.update` options

| key | default | meaning |
|---|---|---|
| `layer` | `"Portal UI Layer"` | UI layer of this portal; found by name, spawned as `UILayer` when missing |
| `prefix` | `"PRJ_"` | box names `PRJ_1…PRJ_N`, render target `PRJ_IMG`; searched only below the layer |
| `point_names` | — | explicit point object names (≥ 3) |
| `point_prefix` | `"point_"` | automatic names `point_001, point_002, …` |
| `points_parent` | — | search points only below this object |
| `projection` | `{perspective, fov 90, near 0.01}` | camera projection parameters |
| `options` | `{}` | `margin`, `pairing`, `model`, … (§ 4) |
| `color` | — | `{r,g,b,a}` written to the render target; default white untouched |
| `image_options` | — | extra `float`/`integer`/`string`/`bool` option groups for the render target; `ReferenceCamera`/`URL` are never written |
| `verify` | `true` | read back every written option |
| `keep_visible_behind` | `false` | do not hide the chain when all points are behind |
| `prev_camera` | — | overrides the position portal.update remembers (see § 5) |
| `portal_moved` | `false` | the frame in which you moved the point props: no crossing, the state re-anchors |
| `portal_offset` | — | `{x,y,z}` cm added to every point prop on the frame whose crossing was accepted: the portal travels, and the state re-anchors by itself (§ 5) |
| `move_portal` | `true` | the switch for `portal_offset`: `false` leaves the portal in place, the one-end portal, with the vector still configured |
| `reanchor` | `false` | the frame right after a PLAYER teleport: the stored position is dropped, and in a `portal.update_all` group this applies to every portal |
| `name` | the state key | the name arbitration reports for this portal (`suppressed_by`, `hidden_by`, `winner`) |
| `camera` / `viewport` | — | an override; `portal.update_all` reads them once for the whole group |
| `fixed_plane_sync` | `false` | Use the stationary plane tolerance and enable early dispatch under the [v5 conditions](DEVELOPER.md#stationary-crossing-order-v5). |
| `cross_frames` | `1` | Frames of linear camera prediction for crossing only. Use numeric `0` for the measured position. |
| `debug` / `debug_limit` | `false` / `300` | Record bounded diagnostics in the shared `PORTAL_DEBUG.frames` table. |
| `cross_mode` | `"aperture+cover"` | `"aperture"` = hit point inside the aperture only, `"plane"` = the sign change alone |
| `cover_back` | `0.25` | fraction of the portal size the coverage sample sits before the crossing point |
| `max_step` | `4 × portal size` | a bigger step is a teleport: no crossing for it; `false` turns the rule off |
| `cross_cooldown` | `1` | frames after a fired crossing in which none may fire |
| `cross_band` | `0` (off) | cm: after a crossing has fired, a crossing BACK over the same plane is refused until the camera has been this deep on the side it was sent to (`cross_suppressed = "cross_band"`, `cross_reach` says the depth). Bigger than the depth the teleport leaves the player at, and the portal becomes ONE-WAY |
| `cross_window` / `cross_limit` | `90` / `5` | the storm bound: more than `cross_limit` accepted crossings inside `cross_window` frames stops the firing |
| `cover_enter` | `0.999` | the fullscreen latch ENTERS when `result.cover_ratio` reaches this fraction of the viewport area |
| `cover_exit` | `0.995` | and EXITS at or below this: two thresholds so a coverage measurement between them changes nothing |
| `commit_fullscreen` | `true` | while the latch is closed every pool box is written with `IDENTITY_PARAMS` (see § 4) |
| `on_plane_cross` | — | raw plane sign change using the configured prediction, dispatched after the solve |
| `on_cross` | — | the accepted crossing, after the mode filter and the state |
| `on_behind` | — | called every run with all points behind |
| `on_fullscreen` / `on_fullscreen_exit` | ignored | Read `result.fullscreen_enter` and `result.fullscreen_exit` instead. |
| `group` | `"default"` | the ownership record for one `portal.update_all` call, so two independent groups cannot answer for each other |
| `arbitrate_band` | `20` cm | ownership is sticky inside this band, and a near tie inside it refuses the teleport (§ 4) |
| `arbitrate` | `true` when more than one portal is given | `false` keeps the old behaviour: nothing hidden, every portal fires |

`portal.update_all` returns `{ status, portals = { the per-portal results in the order given },
winner, winner_key, depth, candidates, ambiguous, hidden_by, group, band, camera_position,
viewport }`. Every portal result also carries `covers_screen`, `owns_screen`, `depth`,
`ambiguous_portal` and `suppressed_by` (§ 4). `portal.clear_cache()` clears the ownership records
with the rest of the state, and `portal.remove_chain` drops the record naming the portal it removes.

---

## 6. Error codes

`portal.update` / `solve` return `{status = "error", stage, code, message}`.
Nothing is written to the UI for an invalid result.

| code | stage | what it means |
|---|---|---|
| `invalid_input` | input | input is not a table |
| `invalid_points` | input | < 3 points, > 64, non-finite, coincident points, collinear, non-coplanar, points inside the others (non-convex), zero edge |
| `invalid_camera` | projection | fov out of (0, 179.9), `near ≤ 0` (perspective), `far ≤ near`, unknown projection type, missing orientation, `up` ∥ `forward` |
| `invalid_viewport` | projection | viewport width/height missing, non-finite, ≤ 0 |
| `not_visible` | projection | polygon outside the view volume; `behind_camera = N` (all → chain hidden) |
| `degenerate_polygon` | projection | polygon edge-on (thinner than 0.25 px) |
| `non_convex` | decomposition | projected polygon is not convex |
| `degenerate_parallelogram` | decomposition | strip directions nearly parallel, zero-length side |
| `decomposition_failed` | decomposition | polygon leaves a parallelogram beyond tolerance |
| `singular_matrix` / `mirrored_matrix` / `invalid_matrix` | frame_solver | transform cannot be decomposed into the 7 options |
| `invalid_scale` / `invalid_shear` | frame_solver | decomposition outside the configured limits |
| `solver_mismatch` | frame_solver | recomposed frame corners differ beyond tolerance |
| `verification_failed` | verification | frame intersection ≠ reference polygon beyond 1e-3 px |
| `missing_layer` | apply | UI layer not found and not created |
| `spawn_quota` | apply | game refused a spawn; run the call again next frame |
| `pool_too_small` | apply | the solve needs more boxes than the pool for its point count; impossible with the current bound (`boxes ≤ points + 4`), so please report it |
| `readback_mismatch` | apply | the written option did not read back (tolerance 1e-3 relative) |
| `engine_error` | engine | a `wl_*` function raised an error; the original message is kept |

---

## 7. Troubleshooting

- **"point_001 not found"** — the point props exist in the scene; check the
  names (exact case), `points_parent`, and that `portal.update` runs after the
  bundle. Engine errors now come back as `engine_error`, not "not found".
- **The cut is a small triangle near a corner** — you passed `near = 10`; the
  portal is a UI cut-out, use `near = 0.01` (default).
- **`spawn_quota` on the first frames** — expected; the box pool (N + 4 boxes plus
  the render target) fills over a few frames. Nothing is broken meanwhile: the
  render target hangs under the deepest box that exists.
- **A box in the chain seems to do nothing** — it is a pool spare holding the
  identity transform, which passes its parent's rect through unchanged. That is
  what keeps the chain from being rebuilt while the portal changes shape.
- **The image is offset when scaled** — check the UI scale: `portal` reads
  `wl_get_ui_scale()`; a hand-built chain must use the same `root`/`base` model.
- **Shear angles near 89°** — some matrices cannot be expressed with rotation 0;
  set `model.mode = "optimal"` (minimizes the largest shear) or `"rotation"`.
