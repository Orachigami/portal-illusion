# 3D rectangle → clipped screen polygon → nested UI frames (Lua 5.3)

Implementation of `TASK.md`. The visible screen projection of a 3D rectangle
is rebuilt from nested, clipping UI Vertical Boxes. Each box shows one
parallelogram. The deepest UI Image is visible only where all the boxes
overlap.

```
src/vector.lua          2D/3D vectors, atan2 without math.atan2
src/matrix.lua          4x4 matrices, 2D affine maps (mul, inverse, singular check)
src/polygon_clip.lua    Sutherland-Hodgman: homogeneous (clip space) and 2D half-planes
src/polygon.lua         normalize, convexity, half-planes, containment, border edges
src/projection.lua      camera basis, perspective/orthographic, clipping, divide, pixels
src/parallelogram.lua   polygon -> strips -> paired parallelograms
src/frame_solver.lua    parallelograms -> relative transforms -> 7 UI options
src/unreal_adapter.lua  the only module that calls wl_* functions
src/main.lua            solve / reconstruct / apply / run_in_game
tests/test_all.lua      automated tests (projection, geometry, transforms, adapter)
tests/cases.lua         deterministic random scenes, named scenes, fake engine
tests/sandbox_check.lua runs the bundle with the game sandbox's missing functions removed
tools/build_bundle.lua  -> dist/game_bundle.lua (single chunk, no require needed)
tools/make_examples.lua -> examples/*.svg + *.txt
```

## Run

```bash
lua tests/test_all.lua
```

```bash
SEEDS=5000 lua tests/test_all.lua
```

```bash
lua tools/build_bundle.lua && lua tests/sandbox_check.lua && lua tools/make_examples.lua
```

`luajit` also works. The code uses only the subset shared by Lua 5.1, LuaJIT and 5.3.
It avoids everything the game sandbox lacks: `require` (the bundle supplies its own),
`table.concat`/`unpack`, `setmetatable`, `math.atan2`, `string.rep`, `load`, `io`.

## Algorithm

1. **Input check.** The input is 4 finite, distinct, coplanar points. They are
   put in cyclic order around their centroid, so "bow-tie" input orders such as
   TL, TR, BL, BR work.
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
`wl_get_camera_rotation()` returns `(roll, pitch, yaw)` in `(x, y, z)`; this was verified live (NOTES §12.7),
and the adapter converts it.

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
- `invalid_input`, `invalid_points` (NaN, fewer than 4 points, duplicates, non-coplanar, zero edge)
- `invalid_camera` (fov, near, far, type, missing orientation, up ∥ forward), `invalid_viewport`
- `not_visible` (empty clip result, all points behind the camera), `degenerate_polygon` (edge-on or thinner than 0.25 px)
- `non_convex`, `degenerate_parallelogram`, `decomposition_failed`
- `singular_matrix`, `mirrored_matrix`, `invalid_matrix`, `invalid_scale`, `invalid_shear`
- `solver_mismatch`, `verification_failed`

`main.apply` validates every value before the first write. The adapter writes each option, reads it
back, and stops on the first mismatch.

## In the game

1. Run `dist/game_bundle.lua` once (for example as the Code of a Lua prop). It defines the global `WF`.
2. Run:
   ```lua
   local r = WF.main.run_in_game{
     api         = _G,   -- optional: table that holds the wl_* functions (default: _G)
     point_names = { "point_001", "point_002", "point_003", "point_004" },
     projection  = { type = "perspective", fov_deg = 120, near = 10 },
     prefix      = "PRJ_",
   }
   print(r.status, r.code, r.message, r.vertex_count, r.frame_count)
   ```
   This builds `UI Layer → PRJ_1 … PRJ_N (UIVerticalBox) → PRJ_IMG (UIRenderTarget)`, writes and verifies the 7 options
   on each box, and colors the image. Surplus boxes from a longer earlier chain are deleted.
   `WF.unreal_adapter.remove_chain("PRJ_")` cleans up.
   If the result is `missing_game_functions`, the bundle cannot reach the `wl_*` functions
   from where it was executed; pass `api = _G` from the calling prop. `WF.unreal_adapter.check_api()`
   lists what is missing, `print(WF.unreal_adapter.api_types())` prints the Lua type of each.
   Game functions are C++ bindings: their `type()` may be `userdata`/`table`, not `function`. Engine errors come back as `engine_error` with the original message.
   **Visibility:** if all points are behind the camera, `run_in_game` returns `not_visible` and hides the chain
   (`wl_set_object_visibility(PRJ_1, false, true)`, `result.hidden = true`). The next successful apply shows it again.
3. **Spawn quota:** the game spawns only about 3 new props per executed chunk. If the result is
   `spawn_quota`, run the same call again; existing boxes are reused.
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
- `main.solve` / `run_in_game`: done automatically. The result is in `result.image.params` and is
  written to `PRJ_IMG`.
- Existing or hand-built hierarchy, in the game:
  ```lua
  WF.unreal_adapter.restore_image{ boxes = { "Box A", "Box B" }, image = "Picture",
    image_options = { string = { Image = "..." } } }   -- or { prefix = "PRJ_" }
  ```
  This reads the boxes' options, computes the inverse, then writes and checks the image's 7 options.
  It also sets `RenderWidth`/`RenderHeight` (integers) and any extra options from `image_options`.
  The content layer is a **UIRenderTarget**. Its color is left at the default (white) unless `color` is given.
  `ReferenceCamera` and `URL` are never written, even if they are passed in `image_options`:
  `ReferenceCamera` is set up by hand in the game.
- Pure math: `main.restore_image({ {XScale=2, YScale=2}, ... }, { width=1920, height=1080 })`.
- `options.model.image_rect = {x, y, w, h}` places the original image in a part of the screen instead of the full viewport.

## What is verified, and what still needs the live game

Verified offline, 2026-12-02, LuaJIT 2.1 (see `docs/test_results.txt`):
- 7,026 checks pass by default, and 26,741 pass with `SEEDS=3000`.
- Projection: matches the pinhole formula, finite and in-viewport on random scenes, exact edge intersections,
  vertex counts 3/4/5/6/7/8, near plane (including points 1e-9 from it), far plane, orthographic, bow-tie input.
- The session-7g scene from `NOTES.md` reproduces the 8 recorded live vertices to within 0.1 px.
- Geometry: every frame contains the polygon, every edge is covered, the intersection equals the polygon.
  Pixel sampling found 0 missing and 0 extra pixels.
- Transforms: compose/decompose round trip in all 4 modes, UMG order and pivot, relative chain exact
  (≤ 1e-6 px), absolute-as-local shown to be wrong, content layer back to identity, UI scale / pivot / base variants.
- Adapter on a fake engine: parents, options, read-back, surplus deletion, no writes for invalid results, spawn quota.
- The bundle runs with the sandbox's missing functions removed (`tests/sandbox_check.lua`).

**Not verified yet: the real render (TASK 10.4).** It needs the game. The frame model above is the
standard UMG render transform. Earlier live probes (NOTES §10c) agree with it for one level:
center pivot, `XPositionOffset` as a center offset, shear applied after scale. Before trusting deep
chains, check these in the game:

1. A 2-box chain whose parent has non-zero scale and shear: is the child's `XPositionOffset` in parent-local units
   (the UMG model, used here) or in screen pixels?
2. The sign and pivot of `RotationOffset`. If rotation misbehaves, set `options.model.mode = "shear"` or keep `"auto"`.
   Most frames use rotation 0, but not all.
3. Then compare a window screenshot of the chain against `result.polygon`, with tolerances of 0.5 px on corners and 2 px on edges.

The earlier 8-box chain failed live (NOTES §10–10c). It used one strip per edge with offsets up to
about 2150 px and scales above 2. Here an octagon needs 1–2 boxes, and offsets stay near the screen.
That makes the live check much smaller.
