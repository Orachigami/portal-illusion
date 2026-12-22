# 3D portal polygon → clipped screen polygon → nested UI frames (Lua 5.3)

User documentation for portal builders: `DOCUMENTATION.md` (concepts, end-to-end
setup, usage examples, visuals). Developer API reference: `DEVELOPER.md`.
Frame construction schema: `docs/frame_schema.svg`; per-scene pictures:
`examples/*.svg`.

The visible screen projection of a flat 3D portal
(a rectangle, or any convex polygon given by N ≥ 3 points) is rebuilt from
nested, clipping UI Vertical Boxes. Each box shows one parallelogram. The
deepest UI Render Target is visible only where all the boxes overlap.

## Stationary portals (v5)

For a desert and dungeon linked by a fixed opening, the camera determines which
environment fills the view. A crossing through the opening swaps the two areas.
Walking around the frame leaves them in place. If the camera springs back
through the opening while the character is still in the desert, the viewer
should see the dungeon with the character visible through the portal.

1. Build and load `dist/game_bundle.lua` once. Check `WF.portal.fixed_plane_v5`.
2. Run the [stationary portal setup](DOCUMENTATION.md#stationary-portal-v5)
   once per rendered frame. It uses the measured camera position and allows
   an immediate reversal. The library default predicts one frame ahead.
3. Swap the area roots in `on_cross`. Fullscreen coverage controls rendering only.

See [crossing order and state](DEVELOPER.md#stationary-crossing-order-v5)
for the conditions that allow the swap to run before the UI solve.

## Repository layout

```
src/vector.lua          2D/3D vectors, pure Lua everywhere (the engine vector math is not used), atan2
src/matrix.lua          4x4 matrices, 2D affine maps (mul, inverse, singular check)
src/polygon_clip.lua    Sutherland-Hodgman: homogeneous (clip space) and 2D half-planes
src/polygon.lua         normalize, convexity, half-planes, containment, border edges
src/projection.lua      camera basis, perspective/orthographic, clipping, divide, pixels
src/parallelogram.lua   polygon -> strips -> paired parallelograms
src/frame_solver.lua    parallelograms -> relative transforms -> 7 UI options
src/portal.lua          the only module that calls wl_* functions: box pool + the per-frame loop (portal.update, portal.update_all, on_cross)
src/main.lua            geometry only: solve / reconstruct / restore_image / validate_result / plane_state / cross_test
tests/test_all.lua      automated tests (projection, geometry, transforms, portal chain on a fake engine)
tests/cases.lua         deterministic random scenes, named scenes, fake engine
tests/sandbox_check.lua runs the bundle with the game sandbox's missing functions removed
tools/build_bundle.lua  -> dist/game_bundle.lua (single chunk, no require needed)
tools/make_examples.lua -> examples/*.svg + *.txt
```

## Run

```bash
lua tests/test_all.lua
lua tests/test_crossing_area_swap.lua
```

```bash
SEEDS=5000 lua tests/test_all.lua
```

```bash
lua tools/build_bundle.lua && lua tests/sandbox_check.lua && lua tools/make_examples.lua
```

**Vector math.** `vector.lua` is pure Lua — one implementation in the game and in the
tests. There is no load-time check for the `wl_vector_*` globals and no rebinding; the
game shares one Lua context, so the pure functions run there as they do offline. The
engine's single precision can only enter through the values it hands us (object
positions, camera position and rotation, UI scale, and the float options it stores);
the tests round exactly those inputs to float32, and every named scene still solves
(worst self-check 2.8e-5 px, worst error after the engine round trip 6.3e-5 px).
The hot loops (clipping, frame solving) use plain arithmetic in any case.

`luajit` also works. The code uses only the subset shared by Lua 5.1, LuaJIT and 5.3.
It avoids everything the game sandbox lacks: `require` (the bundle supplies its own),
`table.concat`/`unpack`, `setmetatable`, `math.atan2`, `string.rep`, `load`, `io`.

## Algorithm

1. **Input check.** The input is N ≥ 3 finite, distinct, coplanar points
   (4 for a rectangle; 3, 5, 6 … for other portal shapes, up to 64). They are put
   in cyclic order around their centroid, so any input order works (for example the
   "bow-tie" order TL, TR, BL, BR). The polygon must be convex: a point that lies
   inside the others is rejected with `invalid_points`.
2. **Projection without early division.** world → view (UE axes: X forward,
   Y right, Z up) → homogeneous clip space `(X, Y, Z, W)`.
   - Perspective: `X = x·kx`, `Y = y·ky`, `W = depth`. `kx = 1/tan(fov/2)`.
     `ky = kx·vw/vh`, or `1/tan(fov_y/2)` when `fov_y_deg` is given (use this for a calibrated, non-square law).
     `Z` is the GL depth for a finite `far`, or `depth − 2·near` for an infinite far plane.
   - Orthographic: `X = 2x/width`, `Y = 2y/height`, `W = 1`.
3. **Clipping.** Sutherland-Hodgman runs on the 4D vertices against `−W≤X≤W`, `−W≤Y≤W`,
   near `Z≥−W`, and far `Z≤W` when a far plane is set. New vertices are interpolated in clip space.
   The X/Y planes are the viewport borders, so this is real geometric clipping, not clamping.
   The result can have 3 to 10 vertices.
4. **Divide and map to pixels.** The near plane guarantees `W ≥ near > 0`.
   The default near plane is **0.01 cm**, not the renderer's 10 cm. The portal is a UI cut-out, not geometry
   clipped by the renderer, so everything in front of the eye is visible. With a 10 cm near plane, a camera a few cm
   from the portal plane lost most of the cut: a small triangle instead of the rest of the screen.
   Pixels: `sx = (X/W+1)/2·vw`, `sy = (1−Y/W)/2·vh` (origin top-left, y down). Values within 1e-7 px
   of a border snap to it; this only removes rounding noise.
   The polygon is then normalized: duplicates and collinear points are removed and the orientation is made positive.
   A polygon that is degenerate, thinner than 0.25 px, or not convex is rejected with an error.
5. **Decomposition into parallelograms** (`parallelogram.lua`).
   - Each edge direction gives a *strip*: the band between the edge line (the tight side) and the
     farthest polygon vertex plus a margin (default 4 px). If there is an exactly parallel opposite
     edge, that side is tight too, so a rectangle needs one strip per edge pair.
   - Edges that lie on the viewport border are skipped, because the screen already clips them.
   - Two non-parallel strips intersect in a parallelogram. Its tight sides lie on polygon edges and
     its loose sides lie outside the polygon.
   - Pairing (`"best"`, the default): among pairings in which every pair meets at ≥ 11.5°, pick the
     fewest frames, then the widest smallest angle. A strip with no good partner gets a
     perpendicular filler strip. `"adjacent"` pairs edges in polygon order, as the task wording does.
   - **Frame count is automatic:** `ceil(strips/2) ≤ frames ≤ strips`. Examples: rectangle → 1,
     octagon from the screen cutting a diamond → 1, generic perspective quad → 2.
   - Why the intersection is exact: every frame contains the polygon, and every polygon edge is a side
     of some frame. So the intersection of the frames (and the screen) equals the polygon.
6. **Relative transforms** (`frame_solver.lua`). Target `A_k` maps the box's layout rect onto parallelogram k.
   Each box gets `G_k = A_(k−1)⁻¹ ∘ A_k`. `A_(k−1)` is the chain *recomposed from the decoded options*,
   so rounding does not accumulate. The deepest UI Image gets `A_N⁻¹ ∘ viewport`, so it renders as a
   plain full-screen layer in screen space.
7. **Self-check.** The options are decoded again with the forward engine model, the frames are
   intersected with the screen, and the result must match the reference polygon within 1e-3 px.
   Otherwise `status = "error"`.

## Coordinate systems and transform order

| space | origin / axes | units |
|---|---|---|
| world | UE: X forward, Y right, Z up (left-handed) | cm |
| view | camera at 0, x right, y up, z = depth | cm |
| clip | `(X, Y, Z, W)` homogeneous; visible: `−W≤X,Y≤W`, `Z≥−W` | — |
| screen | top-left pixel corner, x right, y down | px |
| frame local | box layout rect `[0,w]×[0,h]` (default: fills its parent, `w×h = viewport`) | UI units |

Camera orientation: either `rotation = {pitch, yaw, roll}` in degrees, or `forward` (+ optional `up`).
`wl_get_camera_rotation()` returns `(roll, pitch, yaw)` in `(x, y, z)`; this was verified live,
and `portal.read_camera` converts it.

**One frame (FWidgetTransform order):** Scale → Shear → Rotation → Translation, about the render pivot `p`
(default: the center):

```
G(c) = base.xy + p + T + M·(c − p)
M    = R(RotationOffset) · Sh(XShear, YShear) · S(XScale, YScale)
S  = [[sx, 0], [0, sy]]
Sh = [[1, tan XShear], [tan YShear, 1]]        angles in degrees, |angle| ≤ 89
R  = [[cos, −sin], [sin, cos]]                 degrees, positive = clockwise on screen
T  = (XPositionOffset, YPositionOffset)        in the PARENT's local units
```

**Nesting:** `A_k = root ∘ G_1 ∘ … ∘ G_k`. `root` is the UI Layer → screen map, which is the UI scale and is
identity at scale 1. A child stores the *relative* transform. Writing absolute values into a child is
wrong, and a test checks that it fails.

**Decomposing `M` into options** (`model.mode`):
- `"auto"` (default): rotation 0 with both shears, as long as both shears stay ≤ 60°.
  Otherwise `"optimal"`.
- `"optimal"`: a rotation search that minimizes the largest shear angle.
- `"rotation"`: QR decomposition, with `YShear = 0`.
- `"shear"`: rotation always 0. This can fail for some matrices.

On 200 random scenes, the options stayed in these ranges: |offset| ≤ 1305 px, scale ≤ 10.8, |shear| ≤ 59.3°.
The model is configurable: `pivot`, `base` (layout rect), `image_base`, `root`, `max_shear_deg`, scale limits.

## Error handling

`main.solve` returns either `{status="ok", ...}` or `{status="error", stage, code, message}`.

Possible codes:
- `invalid_input`, `invalid_points` (NaN, fewer than 3 points, duplicates, non-coplanar, not convex, zero edge)
- `invalid_camera` (fov, near, far, type, missing orientation, up ∥ forward), `invalid_viewport`
- `not_visible` (empty clip result, all points behind the camera), `degenerate_polygon` (edge-on or thinner than 0.25 px)
- `non_convex`, `degenerate_parallelogram`, `decomposition_failed`
- `singular_matrix`, `mirrored_matrix`, `invalid_matrix`, `invalid_scale`, `invalid_shear`
- `solver_mismatch`, `verification_failed`

`portal.apply` validates every value before the first write. The chain writes each option, reads it
back, and stops on the first mismatch.

## In the game

1. Run `dist/game_bundle.lua` once (for example as the Code of a Lua prop). It defines the global `WF`.
2. Run (every frame):
   ```lua
   local r = WF.portal.update{
     layer      = "Portal UI Layer",  -- this portal's UI layer (default "Portal UI Layer")
     prefix     = "PRJ_",
     -- points: point_001, point_002, ... are found automatically (3 or more);
     -- or point_names = {...}, point_prefix = "point_", points_parent = "My Portal"
   }
   print(r.status, r.code, r.message, #(r.point_names or {}), r.vertex_count, r.frame_count)
   ```
   This builds `Portal UI Layer → PRJ_1 … PRJ_N (UIVerticalBox) → PRJ_IMG (UIRenderTarget)`, writes and
   verifies the 7 options on each box. The default projection is `{ type = "perspective", fov_deg = 90, near = 0.01 }`.
   - **Points:** without `point_names`, the script uses `point_001`, `point_002`, … for as long as they exist.
     Adding or deleting point objects changes the portal shape. The box pool is sized to the points: `points + 4` boxes exist, created once - the most any view of that many points can need:
     the boxes this frame does not need (the spares) hold the identity transform: such a box fills its parent, so it cuts nothing, the render target stays under the deepest pool box, and an untouched spare costs no writes at all. Changing shape spawns and deletes nothing.
   - **UI layer:** found by name, or spawned as a `UILayer` with that name when it does not exist. The boxes and
     the render target are searched only **below** that layer (`wl_get_object_below`). If the layer is deleted,
     the next call spawns the layer and the whole chain again. Found objects are cached and re-checked with
     `wl_is_object_valid`, so the per-frame cost is one `wl_get_object` call.
   - **Several portals:** give each one its own `layer` (and its points their own parent with `points_parent`).
     The same `prefix` can then be reused, because names are only looked up inside each layer.
   - **Render target size:** a newly spawned `UIRenderTarget` gets `RenderWidth`/`RenderHeight` = the screen
     size in LAYOUT units (screen / `ui_scale`, so 1920x1080 at scale 1). After that they are written only
     when the value changes. Whether the game's `RenderWidth` is a layout size or a texture size has not
     been checked at a UI scale other than 1.
   - `WF.portal.remove_chain("PRJ_", { layer = "Portal UI Layer", remove_layer = false })` cleans up.
   - Game functions are called directly (`wl_get_object(name)`, …): the game's Lua context is shared by every
     script, so no `api` table is needed. An error raised by a game function (or a missing one) is caught by
     `portal.update` and returned as `engine_error` with the original message.
   - **Visibility:** if all points are behind the camera, `portal.update` returns `not_visible` and hides the chain
     (`wl_set_object_visibility(PRJ_1, false, true)`, `result.hidden = true`). The next successful apply shows it again.
    - **Crossing modes.** The default `aperture+cover` requires an inside hit and full
      viewport coverage at a sample before the hit. The stationary setup uses
      `aperture` so a sideways or rear crossing works too. The raw plane test
      also detects passes outside the frame. Use `on_cross` for accepted crossings.
    - **Moving the portal.** Supply `portal_offset` only when the point props
      should travel after an accepted crossing. For an externally moved frame,
      pass `portal_moved = true` once to reset the reference. Swapping the
      environments leaves the frame fixed and preserves crossing history.
    - **Fullscreen commit band:** the latch ENTERS at 0.999 of the viewport area
      (`result.cover_ratio`) and EXITS at 0.995 (`cover_enter` / `cover_exit`) - two values,
      because `fills_screen` is one hair wide and a camera walking near the aperture edge
      crosses that hair every frame. While the latch is closed every pool box is written
      with `IDENTITY_PARAMS` (`WF.portal.commit_chain("PRJ_", opts, pool)`), so the chain
      cuts exactly the viewport rect and no sliver of the real world shows at either edge;
      the frame is still MEASURED, only not drawn. `WF.portal.uncommit("PRJ_")` writes the
      real shape on the next frame, and a COMMITTED chain is never hidden by a frame whose
      points are all behind the camera.
    - **Which portal owns the screen:** with several portals, `WF.portal.update_all{ portals = { ... } }`
      measures every portal before anything is drawn. Only a portal that covers the whole screen from
      the current camera and is strictly in front can win; the nearest one does, and ownership stays
      with the recorded owner until another is nearer by more than `arbitrate_band` (20 cm), so two
      close portals cannot flicker. A tie inside the band decides the picture but refuses the teleport
      (`ambiguous_portal`). Only the winner's callbacks run; a loser is hidden with one visibility call
      and reports `suppressed_by`. A portal that covers nothing draws its own shape, and a portal
      behind the camera never wins. One exception: the portal the camera is PASSING THROUGH owns that
      frame whatever its coverage measures, because on the crossing frame the camera is already past
      its plane and coverage cannot see it — that is exactly the frame where the wrong image would
      otherwise be shown.
3. **Spawn quota:** the game spawns only about 3 new props per executed chunk. If the result is
   `spawn_quota`, run the same call again; existing objects are reused. A first run with many points (or after the
   layer was deleted) may need a few frames.
4. Pure geometry without the UI: `WF.main.solve{points=…, camera=…, projection=…, viewport=…}`.

## Content image: reverting the parent transforms

The UI Image sits on the lowest level, under the deepest Vertical Box. It gets the
inverse of the whole parent chain, so it renders exactly where it would be without any
parents. Each box cuts it, and only the fragment inside the projected polygon stays visible.

```
G_img = A_parent⁻¹ ∘ target        A_parent = root ∘ G_1 ∘ … ∘ G_N
target = image rect → image_rect on screen (default: the full viewport)
```

- One parent with only a scale: `XScale 2 → 0.5`.
- One parent with only a rotation: `30° → −30°`. With only an offset: `100 → −100`.
- In every other case the whole affine chain is inverted, not each option on its own:
  - A parent with scale 2 and offset 100 gives the image an offset of −50, because the
    parent's scale also applies to the image's offset.
  - Shear and rotation do not commute with scale.
  - The tests show that inverting each option separately misplaces the image by tens to
    hundreds of pixels.

Usage:
- `main.solve` / `portal.update`: done automatically. The result is in `result.image.params` and is
  written to `PRJ_IMG`.
- Existing or hand-built hierarchy, in the game:
  ```lua
  WF.portal.restore_image{ boxes = { "Box A", "Box B" }, image = "Picture",
    image_options = { string = { Image = "..." } } }   -- or { prefix = "PRJ_" }
  ```
  This reads the boxes' options, computes the inverse, then writes and checks the image's 7 options.
  It also sets `RenderWidth`/`RenderHeight` (integers) and any extra options from `image_options`.
  The content layer is a **UIRenderTarget**. Its color is left at the default (white) unless `color` is given.
  `ReferenceCamera` and `URL` are never written, even if they are passed in `image_options`:
  `ReferenceCamera` is set up by hand in the game.
- Pure math: `main.restore_image({ {XScale=2, YScale=2}, ... }, { width=1920, height=1080 })`.
- `options.model.image_rect = {x, y, w, h}` places the original image in a part of the screen instead of the full viewport.

## What is verified

- **Live:** the user tested the pre-refactor build in the game with camera FOV 90; the cut and the
  restored render target are correct. The 2026-12-10 refactor (`WF.portal.update`, pure-Lua vectors,
  `WF.portal.*`) and the fixed box pool were executed and confirmed by the user in the live game on 2026-12-10 18:20 (+01:00).
- **v5 offline verification.** The rebuilt bundle passed the sandbox check.
  The default suite passed 9,088 checks with zero failures, and
  `tests/test_crossing_area_swap.lua` passed separately. The latter exercises
  the repository example. Use the in-game checks in the stationary setup to
  verify camera collision and frame timing.
- **Earlier offline coverage** (see `docs/test_results.txt`).
  - Engine inputs are rounded to float32 (object positions, camera, UI scale, stored float options);
    all 9 named scenes still solve through `portal.update` (worst self-check 2.8e-5 px, worst error after
    the engine round trip 6.3e-5 px). The vector-backend mock is gone with the backend it tested.
  - Projection: matches the pinhole formula, finite and in-viewport on random scenes, exact edge intersections,
    vertex counts 3/4/5/6/7/8, near plane (including points 1e-9 from it), far plane, orthographic, bow-tie input.
  - Camera 0.5–30 cm from the portal plane next to a corner, with 3 points behind it: the cut matches ray casting
    (0 % mismatch). With the old 10 cm near plane, the mismatch was up to 80 %.
  - N-point portals (3, 5, 6, 8, 12 points, random order and placement): exact, and they match ray casting.
    The number of boxes grows slowly: a 12-gon needs at most 6, and the pool sized for 12 points is 16 boxes, of which a 4-point portal ever used 5 in 1,435 random scenes.
  - The 8-vertex scene recorded in a live session reproduces the recorded vertices to within 0.1 px.
  - Geometry: every frame contains the polygon, every edge is covered, the intersection equals the polygon.
    Pixel sampling found 0 missing and 0 extra pixels.
  - Transforms: compose/decompose round trip in all 4 modes, UMG order and pivot, relative chain exact
    (≤ 1e-6 px), absolute-as-local shown to be wrong, content layer back to identity, UI scale / pivot / base variants.
  - `portal` on a fake engine: parents, options, read-back, the box pool (an identity spare proven to cut nothing, reshape up and down with the spawn counter frozen, no writes to spares in the steady state, `pool_too_small` reported without creating props), no writes for invalid results,
    spawn quota, layer re-created after deletion (with and without child deletion), two portals with the same
    prefix, the pool resized when points are added or removed (boxes above the pool deleted), render size set when the render target is created.
  - Pool rebuild after a POINT-COUNT change (regression found in review, 2026-12-11): the boxes the previous
    shape used are returned to `IDENTITY_PARAMS`, so the rebuilt chain still draws exactly the polygon — 8 points
    (4 boxes) shrunk to 3 (2 boxes) draws all of it, where before the fix the drawn region was 10 % too small and
    20.8 px off, because the rebuilt chain forgot which boxes were in use.
  - Reverse band across the dead zone (regression found in review, 2026-12-11): a crossing BACK whose previous
    frame fell inside the plane dead zone is still refused by `cross_band`, because the source side is the last
    definite side and not the side the camera is arriving at.
  - The bundle runs with the sandbox's missing functions removed (`tests/sandbox_check.lua`).
- **Live on 2026-12-10 18:20 (+01:00), confirmed by the user:** the 2026-12-10 refactor and the box pool (`WF.portal.update` / `WF.portal.apply`, identity spares instead of deleting boxes, pure-Lua
  vectors, no `wl_vector_*` calls any more), the direct game-function calls, and the changes of 2026-12-04
  (near plane 0.01, N points, own UI layer, render size at creation) ran in the game, as did the
  box pool with its identity spares, and the lookups it relies on: `wl_get_object_below` and `wl_is_object_valid`.
