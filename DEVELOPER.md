# Portal Frames — developer documentation

For portal setup in the game and usage examples, see `DOCUMENTATION.md`.
`README.md` holds the quick algorithm summary and the current test status.

---

## 1. Repository layout

```
src/vector.lua          2D/3D vectors, pure Lua (no engine vector math, no load-time binding)
src/matrix.lua          4x4 matrices, 2D affine maps (mul, inverse, singular check)
src/polygon.lua         normalize, convexity, half-planes, containment, border edges
src/polygon_clip.lua    Sutherland-Hodgman: homogeneous (clip space) and 2D half-planes
src/projection.lua      camera basis, perspective/orthographic, clipping, divide, pixels
src/parallelogram.lua   polygon -> strips -> paired parallelograms
src/frame_solver.lua    parallelograms -> relative transforms -> 7 UI options
src/portal.lua          the only module that calls wl_*: box pool + per-frame loop (portal.update)
src/main.lua            geometry only: solve / reconstruct / restore_image / validate / plane_state
tools/build_bundle.lua  -> dist/game_bundle.lua (single chunk, no require needed)
tools/make_examples.lua -> examples/*.svg + *.txt
tests/test_all.lua      automated tests
tests/cases.lua         deterministic random scenes, named scenes, fake engine
tests/sandbox_check.lua runs the bundle with the game sandbox's missing functions removed
```

Module dependency order (the bundle order):
`vector → matrix → polygon_clip → polygon → projection → parallelogram →
frame_solver → portal → main`. Each module is a table returned at the
end of the file; internal helpers are `local` functions. `portal` requires
`main` (solve, plane_state) and `projection`; `main` never requires `portal`,
so there is no cycle — the bundle's `require` is lazy, which is what lets
`portal` sit before `main` in that list.

## 2. Build, run, test

```bash
lua tests/test_all.lua                # default suite
lua tests/test_crossing_area_swap.lua # area-swap example
SEEDS=5000 lua tests/test_all.lua     # more random scenes
lua tools/build_bundle.lua            # -> dist/game_bundle.lua
lua tests/sandbox_check.lua           # bundle under sandbox constraints
lua tools/make_examples.lua           # -> examples/<case>.svg/.txt
```

Lua 5.3 and LuaJIT 2.1 both work (test results in `docs/test_results.txt`).

**Sandbox constraints** — the game Lua lacks `require`, `load`, `dofile`, `io`,
`setmetatable`, `table.concat`, `table.unpack`, `string.rep`, `math.atan2`.
The code uses only the subset shared by Lua 5.1, LuaJIT and 5.3, plus
`string.format`, `math.atan` (one argument), `table.sort`, `table.remove`.
`vector.atan2` replaces `math.atan2`; the bundle supplies its own `require`.
`tests/sandbox_check.lua` runs the bundle with the missing functions removed.

**Float32:** vector math is pure Lua, so single precision can only enter through the
values the engine hands us and the float options it stores. `cases.float32_engine()`
rounds exactly those (object positions, camera position/rotation, UI scale,
`wl_set/get_object_float_option`); with it installed every named scene still solves
through `portal.update` (worst self-check 2.8e-5 px, worst error after the engine
round trip 6.3e-5 px).

## 3. Pipeline (main.solve)

```
points + camera + projection + viewport
  1 projection.project_polygon     world -> view -> clip -> Sutherland-Hodgman -> pixels
  2 parallelogram.decompose        strips -> pairings -> parallelograms
  3 frame_solver.solve             relative transforms -> 7 options per box + image
  4 self-check: main.reconstruct   decode options, intersect with screen, compare
```

Key algorithm decisions (read the module headers for the full reasoning):

- **Homogeneous clipping before division.** The polygon is clipped in clip
  space against `−W≤X≤W`, `−W≤Y≤W`, `Z≥−W`, `Z≤W` (far, optional). New
  vertices are interpolated in clip space, so points behind the camera never
  divide by a negative W. The X/Y planes are the viewport borders: real
  geometric clipping, not clamping.
- **Near plane 0.01 cm by default** (`projection.DEFAULT_NEAR`). The portal is
  a UI cut-out, not geometry clipped by the renderer, so everything in front of
  the eye counts. With the UE default 10 cm, a camera a few cm from the portal
  plane lost most of the cut (mismatch up to 80 % vs ray casting; with 0.01 —
  0 %).
- **Strips and pairing** (`parallelogram.lua`): one strip per edge direction
  (tight side on the edge, loose side at the farthest vertex + margin), parallel
  opposite edges make both sides tight, border edges are skipped. Two
  non-parallel strips intersect in a parallelogram containing the polygon; the
  intersection of all frames (and the screen) equals the polygon. Pairing
  `"best"` is exhaustive for ≤ 12 strips (fewest frames, then widest smallest
  angle ≥ `PAIR_MIN_SIN = 0.2`, ~11.5°); above 12 strips — reachable from 9 points
  upward, since a clipped N-gon can have N+4 edges — it falls back to the
  `"adjacent"` order, which pairs in edge order and splits a pair below the
  angle into two filler frames.
  Frame count: `ceil(strips/2) ≤ frames ≤ strips`.
- **Relative transforms** (`frame_solver.lua`): `G_k = A_(k−1)⁻¹ ∘ A_k`, where
  `A_(k−1)` is recomposed from the decoded options, so rounding does not
  accumulate down the chain. The image gets `A_N⁻¹ ∘ target`.
- **Self-check** (`main.solve` step 4): options are decoded with the forward
  engine model (`main.reconstruct`), the frames are intersected with the
  viewport, and the polygon must match within `VERIFY_TOL = 1e-3` px;
  otherwise `status = "error"`.

## 4. Widget transform model

UMG `FWidgetTransform` order, about the render pivot `p = pivot · (w, h)`:

```
G(c) = base.xy + p + T + M·(c − p)
M    = R(RotationOffset) · Sh(XShear, YShear) · S(XScale, YScale)
S  = [[sx, 0], [0, sy]]
Sh = [[1, tan XShear], [tan YShear, 1]]   degrees, |angle| ≤ max_shear_deg (89)
R  = [[cos, −sin], [sin, cos]]            degrees, positive = clockwise on screen
T  = (XPositionOffset, YPositionOffset)    in the PARENT's local units
```

- `A_k = root ∘ G_1 ∘ … ∘ G_k` (`root` = UI scale at scale 1 … ; `portal.ui_model`
  fills `root = scale(s, s)` and `base = viewport / s` from `wl_get_ui_scale()`).
- Decomposing `M` into options (`model.mode`):
  - `"auto"` (default): rotation 0 + both shears while both stay ≤
    `auto_shear_deg = 60`; otherwise falls back to `"optimal"`. Pure
    rotation+scale is tried first.
  - `"optimal"`: rotation search minimizing the largest shear (720 samples +
    golden-section refinement).
  - `"rotation"`: QR decomposition, `YShear = 0`.
  - `"shear"`: rotation always 0; can fail for some matrices.
- Limits checked by `check_params`: `scale_min = 1e-4`, `scale_max = 1e4`,
  `max_shear_deg = 89`. On 200 random scenes the options stayed in
  |offset| ≤ 1305 px, scale ≤ 10.8, |shear| ≤ 59.3°.

## 5. Module API reference

### vector.lua

- `vector.is_finite(n)` — number, not NaN/inf.
- `vector.atan2(y, x)` — built on one-argument `math.atan`.
- 2D: `v2, add2, sub2, scale2, dot2, cross2 (z of the 3D cross), len2, dist2,
  lerp2, norm2, finite2, perp2`; 3D: `v3, add3, sub3, scale3, dot3, cross3,
  len3, lerp3, norm3, finite3`. Zero vectors: `norm* → nil`.
- `vector.to3(p)` — accepts `{x=,y=,z=}` or `{1,2,3}`; fresh table or nil.
- `vector.fmt2(a)` — `"(x, y)"` with 3 decimals.
- Pure Lua only: no `lua_impl` export, no `GAME_FUNCTIONS` list, no
  `use_game_functions` / `using_game_functions` — the engine's `wl_vector_*` math
  is never called, and nothing is rebound at load time.

### matrix.lua

- `mat4`: row-major 16 numbers, `mat4_mul`, `mat4_apply(m, {x,y,z,w})`,
  `mat4_identity`, `mat4_is_finite`.
- `affine2` = `{m11, m12, m21, m22, tx, ty}`; `affine_mul(A, B) = A ∘ B`;
  `affine_inverse` → inverse or `nil, "singular_matrix"` (singularity relative
  to entry size, `SINGULAR_EPS = 1e-12`); `affine_apply`,
  `affine_apply_linear` (directions only), `affine_det`, `affine_translation`,
  `affine_scale`, `affine_is_finite`, `affine_max_diff`, `affine_fmt`.

### polygon.lua (2D screen pixels, positive = clockwise on screen)

- `signed_area`, `area`, `bbox`, `copy`, `reverse`, `is_finite`, `to_string`.
- `normalize(poly, eps, min_area)` — merge duplicates, drop collinear, positive
  orientation; `nil, "degenerate_polygon" | "invalid_numbers"`.
- `is_convex(poly, eps)`, `halfplanes(poly)` (`{nx, ny, c, edge}`, inside
  `nx·x + ny·y + c ≥ 0`, unit normals), `inside_distance(poly, p)` (signed px),
  `contains(poly, p, tol)`, `max_outside(a, b)`, `mutual_distance(a, b)`
  (symmetric, 0 when equal), `min_width(poly)`,
  `border_edges(poly, w, h, eps)` (per-edge flags).

### polygon_clip.lua

- `view_volume_planes(with_far)` — the 5/6 clip planes, each
  `{a, b, c, d, name}` with inside `a·x + b·y + c·z + d·w ≥ 0`.
- `clip_homogeneous(poly, planes)` — Sutherland-Hodgman in clip space; new
  vertices interpolated there; returns the clipped list (possibly empty).
- `clip_halfplanes(poly, halfplanes)` — same for 2D half-planes.

### projection.lua

- Constants: `PLANARITY_TOL = 1e-3` (relative), `SNAP_EPS = 1e-7` px,
  `MIN_WIDTH_PX = 0.25`, `DEFAULT_NEAR = 0.01`, `MAX_POINTS = 64`.
- `camera_basis(camera)` — `{pos, f, r, u}` from `rotation = {pitch, yaw, roll}`
  (degrees) or `forward` (+ `up`, default +Z); `nil, err` for invalid.
- `to_view(basis, p)` — world → view (x right, y up, z = depth).
- `build(proj, viewport)` — `P = {kind, vw, vh, kx, ky, near, far}`;
  perspective `kx = 1/tan(fov/2)`, `ky = kx·vw/vh` or `1/tan(fov_y/2)`;
  orthographic `kx = 2/width`, `ky = 2/height`, `W = 1`.
- `to_clip(P, v)` — view → homogeneous clip.
- `clip_to_screen(P, c)` — divide, NDC → pixels (origin top-left, y down),
  snap within 1e-7 px of a border; checks `w ≥ near/2`.
- `project_point(p, camera, proj, viewport)` — single point, `{x, y, depth}`.
- `cyclic_order(points)` — cyclic order around the centroid (fixes bow-tie
  input); returns `ordered, order, normal, centroid`.
- `validate_points(points)` — N ∈ [3, 64], finite, distinct, coplanar, convex
  (any input order); returns `ordered, info` (`order, normal, centroid, size,
  count, planarity, is_rectangle, max_corner_cos`) or `nil, {code, message}`.
- `project_polygon(points, camera, proj, viewport)` — the full pipeline:
  `{polygon, clipped_vertex_count, behind_camera, active_planes, input,
  projection}` or `nil, {code, message}`. Old names `validate_rect`,
  `project_rect` are aliases.

### parallelogram.lua

- Constants: `DEFAULT_MARGIN = 4` px, `MIN_SIN = 0.02`, `PAIR_MIN_SIN = 0.2`,
  `CONTAIN_TOL = 1e-3` px, `PARALLEL_EPS = 1e-13`.
- `strips(poly, opts)` — strip list (tight on the edge; tight on the opposite
  parallel edge when present; `opts.skip_border = {width, height}` drops
  border edges).
- `filler_strip(poly, s)` — perpendicular loose strip for an odd strip.
- `pair(strips, mode)` — pairings `{a_index, b_index}` (`b_index = 0` =
  filler); exhaustive ≤ 12 strips.
- `from_strips(a, b, margin)` — parallelogram `{o, u, v, corners, strips,
  edges, sin}`.
- `corners(par)`, `halfplanes(par)`.
- `decompose(poly, opts)` — `parallelograms, {strips, pairs}` or `nil, err`;
  each parallelogram checked to contain the polygon within 1e-3 px.

### frame_solver.lua

- `PARAM_NAMES` — the 7 option names in write order.
- `make_model(opts)` — `{width, height, base, image_base, image_rect, pivot,
  root, mode, auto_shear_deg, max_shear_deg, scale_min, scale_max,
  max_corner_error}` with defaults.
- `compose_linear(params)` — the 2×2 linear part of the 7 options.
- `params_from_local(G, model, base)` — affine → 7 options per `mode`;
  checks finiteness, scale and shear ranges; `nil, {code, message}`.
- `local_from_params(params, model, base)` — 7 options → affine (the forward
  engine model).
- `target_absolute(par, base)` — affine mapping the base rect onto a
  parallelogram; `rect_corners(A, base)`.
- `chain_absolute(params_list, model)` — forward chain emulation: list of
  params → list of absolute affines.
- `solve(parallelograms, model)` — `frames (params, local_transform, absolute,
  target, corner_error), image, max_corner_error` or `nil, err`; per-frame
  corner error checked against `max_corner_error = 1e-4` px.
- `image_target(model)` — screen rect for the restored image (default full
  viewport, `image_rect` otherwise).
- `restore_image_from_absolute(A_parent, model)` — `G_img = A_parent⁻¹ ∘ target`.
- `restore_image(parent_params_list, model)` — same, from the boxes' option
  tables (outermost first; missing values default to 1/0).

### portal.lua

The only module that references a `wl_*` name; it is the seam the tests replace
with the fake engine, which installs the same globals (`vector.lua` is pure Lua).
Game functions are globals; the game's Lua context is shared by every script.
Engine errors are Lua errors; `portal.update` catches them as `engine_error`.
`portal` owns the whole game loop, and `main` never requires it.

- `config` — `layer_name = "Portal UI Layer"`, `layer_prop = "UILayer"`,
  `box_prop = "UIVerticalBox"`, `image_prop = "UIRenderTarget"`,
  `box_alignment = image_alignment = 3` (Fill; 0 Left/Top, 1 Center,
  2 Right/Bottom, verified live), `set_image_size = true`,
  `protected_options = {ReferenceCamera, URL}` (never written),
  `option_map` (solver name → prop option name), `readback_tol = 1e-3`.
- Reading: `find(name)`, `find_below(name, parent)`, `is_valid(obj)`,
  `find_point(name, opts)`, `get_layer(opts, create)`, `read_viewport()`,
  `ui_scale()`, `root_transform()`, `layout_size()`,
  `ui_model(model, viewport)` (fills `root`/`base` from the UI scale; a
  caller-supplied `root` means the caller describes the layout),
  `read_camera()`, `read_points(names, opts)`, `read_params(obj)`.
- Writing: `write_params(obj, params)` (finiteness check first),
  `write_and_verify(obj, params)` (read back, relative tolerance 1e-3),
  `set_render_size(obj, w, h)` (integer `RenderWidth`/`RenderHeight`),
  `style_image(img, opts)` (color + extra options, protected ones skipped).
- Constants: `IDENTITY_PARAMS` — `XScale = YScale = 1`, shears/offsets/rotation 0 —
  the transform an unused box holds. Under Fill alignment such a box's rect equals
  its parent's, so it cuts nothing: `A_k = A_(k-1)` for every spare, hence the deepest
  pool box carries the same accumulated transform as the deepest used box and the
  image params stay exact. `pool_for_points(n) = n + 4` — the box pool, derived from
  the point array, never from one solve. Bound: one box consumes ≥ 1 strip, strips ≤
  edges of the clipped polygon, and a convex polygon gains ≤ 1 vertex per clip plane
  (X, Y, near, optional far) ⇒ vertices ≤ n + 4 ⇒ `frame_count ≤ n + 4`. Measured
  over 4,000 random 4-point scenes: the bound is reached (8 clipped vertices) while
  the deepest chain ever needed was 5, so permanent spares are the price.
- Chain: `ensure_chain(prefix, pool, opts)` — finds/creates `prefix1…prefix<pool>` +
  `prefixIMG` below the layer, nests `1 → 2 → … → pool → IMG`, sets Fill alignment,
  writes `IDENTITY_PARAMS` into a box it just spawned (so an untouched spare is already
  a passthrough), caches per `layer|prefix` (validated with `wl_is_object_valid`),
  spawns the layer when deleted. Because the game spawns ~3 props per chunk the pool
  fills over ~`ceil((pool + 1) / 3)` frames: `chain.partial` marks an incomplete pool
  and `IMG` hangs under the deepest box that exists, so the portal works from frame 1.
  Boxes are deleted only when the pool itself shrinks (fewer points) — never on a
  shape change. A chain record rebuilt by `ensure_chain` (pool changed with the point
  count, or a cached object went away) CARRIES the previous record's `used` count
  forward: the boxes are the same props, so a box that was a used frame of the old shape
  still carries its transform, and carrying `used` is what makes `apply_chain` return it
  to `IDENTITY_PARAMS` as a spare. Starting the new record at `used = 0` leaves that box
  cutting the image until the shape happens to use it again (found in review 2026-12-11:
  the drawn region was 10 % too small and 20.8 px off after 8 points shrank to 3).
  `apply_chain(result, opts)` — pool from
  `result.diagnostics.point_count` (also stored as `result.pool_size`), writes the
  used boxes + image (+ render size when changed), then writes `IDENTITY_PARAMS` into
  exactly those boxes the previous apply used and this one does not (`chain.used`
  tracks it), with `write_params` — no read-back, since the value is the constant the
  engine accepted at spawn. Steady state: 7 writes per used box + image, none per spare.
  If a solve ever asks for more boxes than the pool it returns `pool_too_small`; the
  check runs before `ensure_chain`, so no prop is created. Also
  `set_chain_visible(prefix, visible, opts)`, `remove_chain(prefix, opts)` (deletes
  the whole pool, returns the number deleted), `restore_image(opts)` (hand-built chains;
  pool spares are read like any box and contribute the identity, so no special case),
  `clear_cache()` (also drops the per-portal loop state), `reset_plane(prefix, opts)` (the
  plane half of that state only), `commit_chain(prefix, opts, pool)` (writes
  `IDENTITY_PARAMS` into every pool box and the render target - the COMMIT band),
  `uncommit(prefix, opts)` (opens the fullscreen latch: the next frame writes the solved
  shape instead).
- Loop: `portal.apply(result, opts)` — `main.validate_result` first (nothing
  written when it fails: `invalid_result`), then `apply_chain`.
  `portal.update(opts)` is the single-portal entry point and `portal.update_all(input)`
  the multi-portal one. The normal path measures the crossing geometry before
  `main.solve`, then dispatches callbacks in `finish_portal`. For multiple portals,
  `arbitrate` chooses the owner between measurement and dispatch. A near tie
  can suppress a crossing. The single stationary path below can dispatch earlier.
  When `portal_offset` is configured, the loop snapshots the vector before callbacks
  and moves the points after an accepted crossing unless `move_portal = false`.
  A successful move resets the plane reference. An invalid offset skips the move.
  `crossing_read` is the read-only half of the crossing decision (side, candidate, state
  suppression), because arbitration has to know which portal the player is passing through before
  it can say who owns the picture; `accept_cross` recomputes the same values and advances the
  state, including for a blocked portal — which side the camera is on is a fact, only the firing is
  a decision. The plane test runs BEFORE the solve on purpose: the frame in which you cross the
  plane is usually one the solver refuses (`not_visible`, `degenerate_polygon`), and the crossing
  must still fire. `portal.cross_state` is keyed like `portal.cache`, `layer .. "|" .. prefix`, and
  carries `frames`, `last_sign`, `cooldown`, `cross_frames`, `prev_camera`,
  `band_side` and `band_reach` (the side a fire armed the reverse band on, and the deepest
  distance seen on it - `crossing_read` measures it, `accept_cross` stores it, even for a
  blocked portal), `fullscreen_committed`, `force_apply`, `arbitration_hidden`. The side a
  crossing CAME FROM is `prev_distance`'s sign when the previous frame was definite, and the
  stored `last_sign` when it fell inside the dead zone (the side the camera is arriving at is
  the wrong one there, and using it let a return through the dead zone bypass `cross_band` -
  fixed 2026-12-11). `portal.ownership` is keyed by group
  and holds the last winner. A COMMITTED frame never runs `apply_chain`, which is where
  `pool_size` usually comes from, so the loop sets `result.pool_size` itself.
  `portal.update` wraps its pass in one `pcall` so a `wl_*` error comes back as `engine_error`;
  `portal.update_all` protects each portal's two halves separately, so one broken prop does not
  cost the whole frame.

### Stationary crossing order (v5)

`WF.portal.fixed_plane_v5` indicates bundle support. The caller enables the
behavior with `fixed_plane_sync = true`. See the [builder setup](DOCUMENTATION.md#stationary-portal-v5).

1. **Sample the camera.** The default crossing endpoint is
   `actual + (actual - previous) * cross_frames`, with a one-frame lead.
   The UI always uses the measured camera. Set `cross_frames = 0` for a
   stationary swap so stopping short cannot trigger a predicted crossing.
2. **Resolve the side.** With fixed sync, aperture mode and zero lead, the
   distance tolerance is `max(1e-10 * portal_size, 1e-14 * max(1, |x|, |y|, |z|))`
   in world units, using the actual camera coordinates. In aperture mode with
   zero lead and no explicit `prev_camera`, the loop retains a segment hit in
   `pending_aperture` while the side is uncertain. A departure to the opposite
   side can reuse that hit when its direction agrees and the new segment has
   no hit. The callback then receives `cross.deferred_hit = true`. Departure
   back to the original side does not count.
3. **Dispatch once.** Early dispatch requires `portal.update`,
   `fixed_plane_sync = true`, `cross_mode = "aperture"`, numeric `cross_frames = 0`,
   a valid crossing record, and both `portal_offset` and `on_plane_cross` omitted.
   `measure_portal` calls `accept_cross` and invokes `on_cross` on acceptance
   before `main.solve`. `finish_portal` reuses `rec.early` so state advances once.
   Adding a raw callback for logging changes the timing. Use the result fields
   instead. Even a one-entry `update_all` uses the arbitration path.
4. **Render.** After a successful area swap, call `uncommit` with the same
   layer and prefix. It clears the latch and requests the solved shape on the
   next successful apply, which can occur in this update. Coverage can latch
   again later. The legacy fullscreen callbacks are ignored.

Keep the plane reference across swaps. A collision-driven camera recovery
through the aperture is a valid viewpoint change even when the player has
walked around the frame. Filtering by player motion or arm length would also
suppress valid camera-only crossings. The actor's gameplay area is a separate
decision outside this rendering module.

For diagnostics, set `debug = true` and inspect `PORTAL_DEBUG.frames` in the
shared Lua context (default limit 300). Compare `camera_position` and
`predicted_position` on the result, then check `cross_candidate`,
`cross_suppressed` and `cross_fired`. A fired crossing records acceptance.
Check the caller's swap result separately if either area failed to move.

### main.lua

- `main.solve(input)` / `main.reconstruct(result)` / `main.restore_image(parent_params,
  opts)` / `main.validate_result(result)` / `main.plane_state(points, cam_pos, prev_pos)`
  / `main.cross_test(points, camera, prev_position, projection_opts, viewport, opts)`
  — signatures, inputs and returns in the source comments and in `DOCUMENTATION.md`
  § 4–5. The game-facing entry points are `portal.apply` and `portal.update`: `main.apply`
  and `main.run_in_game` are gone, `main` has no `wl_*` knowledge, and it never
  requires `portal` (only `vector`, `matrix`, `polygon`, `polygon_clip`,
  `projection`, `parallelogram`, `frame_solver`).
- Tolerances: `VERIFY_TOL = 1e-3` px (self-check), `FULLSCREEN_TOL = 1e-6`
  relative area (`fills_screen`), `PLANE_EPS = 1e-3` relative (`plane_state`),
  `FLOAT_EPS = 1e-7` absolute (the single-precision floor of a camera coordinate near
  1e5 cm: without it a still camera flaps sides every frame), `COVER_BACK = 0.25` of
  the portal size (how far before the crossing point the coverage sample sits).
- Coverage is reported twice by `main.solve`: the boolean `fills_screen` (the 1e-6 tolerance
  makes it one hair wide) and the numbers `cover_area` / `cover_ratio`. The fullscreen latch
  in `portal` tests the NUMBERS, so ENTER and EXIT can sit at different values; the ratio
  also lets a test pin coverage to an exact figure - a plane-parallel rectangle 100 cm away
  with fov 90 on a 1920x1080 viewport gives 9.6 px per centimetre, so a rectangle of half
  width `hy` and centre `200r - 250` clips to exactly `r` of the viewport area.

## 6. Game functions used

Object/UI (`portal.lua`): `wl_get_object`, `wl_get_object_below`,
`wl_is_object_valid`, `wl_editor_spawn_prop`, `wl_editor_delete_object`,
`wl_get_object_parent`, `wl_set_object_parent`,
`wl_get/set_object_float_option`, `wl_get/set_object_integer_option`,
`wl_set_object_string_option`, `wl_set_object_bool_option`,
`wl_set_object_color_option`, `wl_make_color`, `wl_set_object_visibility`,
`wl_get_object_position`, `wl_set_object_position`,
`wl_get_screen_width`, `wl_get_screen_height`, `wl_get_ui_scale`,
`wl_get_camera_position`, `wl_get_camera_rotation`.
No vector functions: `vector.lua` is pure Lua, so no `wl_make_vector` /
`wl_vector_*` name appears anywhere in `src/` — after the 2026-12-10 refactor
the only `wl_*` calls in the library are the object/UI ones above.
The position pair deserves its own line because of what it changed: `wl_get_object_position`
is what `portal.read_points` reads every frame, and `wl_set_object_position` is new since
batch F — the seam now writes props the CALLER owns, on the frame a crossing is accepted
(`portal.move_points`, portal.lua:257-299)
. The official docs also give both a Vector overload
(`wl_set_object_position(obj, vector)`, `wl_get_object_position(obj [, attachment])`); that
overload is docs-only here, never called, because the scalar form is what the code already
reads back. Writing a caller's prop is why the move is verified by read-back at the single-precision
floor (`pos_tol` = 4 × `main.FLOAT_EPS` × |coordinate|) rather than trusted.
Both calls are used in the same world space `portal.read_points` reads, which matters for a portal
whose points hang under `opts.points_parent`: a world write plus a world read is consistent whatever
the parent's own transform is. `wl_set_object_local_position` (and the Vector overloads of both
position calls) exist in the game docs and are deliberately not used. The cost of a move is one
write plus one read-back per point, on the crossing frame only, and no spawn at all — which is the
whole argument for moving the portal instead of building one at the destination.

Facts verified live: `wl_get_camera_rotation` returns `(roll, pitch, yaw)` in
`(x, y, z)`; alignment integers 0/1/2/3 = Left/Center/Right/Fill; boxes clip
children; the game spawns ~3 new props per executed chunk.
Exercised and confirmed live by the user on 2026-12-10 18:20 (+01:00): the `WF.portal.*`
surface as it stands after the 2026-12-10 refactor, the direct game-function calls,
`wl_get_object_below` and `wl_is_object_valid` (the chain lookup and the cache
re-validation), and the box pool — a fixed pool of `points + 4` boxes with identity
spares where the shape needs fewer. What that run does not establish is accuracy:
no numbers were recorded, so every tolerance quoted in `docs/test_results.txt`
remains offline evidence.

## 7. Testing infrastructure

- `tests/cases.lua`
  - `rng(seed)` — Park-Miller generator, identical sequences on every Lua.
  - `random_case(rng)` — random rectangle, camera (position, rotation or
    forward, distance 5–2600 cm), projection (perspective fov 40–120, near
    1–10, optional far; orthographic), optional bow-tie point order.
  - `random_convex(rng, n)` — random convex n-gon in screen space.
  - `named_cases()` — the scenes in `examples/`: `tilted_inside`,
    `diamond_8`, `diamond_7`, `corner_triangle`, `near_plane_wall`,
    `floor_behind_camera`, `orthographic`, `covering_screen`,
    `notes_7g_octagon` (live-recorded 8 vertices; regression check to 0.1 px).
  - `fake_engine()` — installs `wl_*` globals into `_G` emulating objects,
    parents, `wl_get_object_below`, deletion cascade, spawn quota, options
    (float/int/string/bool/color), visibility, screen 1920×1080, UI scale 1.
    Tests run `portal` against it: parents, options, read-back, the box pool
    (identity spares, no prop created on a reshape, no writes to spares in the
    steady state), no writes on invalid results, spawn quota, layer recreation,
    two portals with one prefix, pool resized on point add/remove, render
    size at creation. The helper `chain_ok(fake, layer, prefix, frames, pool)`
    checks the shape: nesting, `IMG` under box `pool`, no box above the pool, and
    every spare holding `IDENTITY_PARAMS`.
  - `float32_engine()` — wraps the wl_* functions that carry numbers
    (`wl_get_object_position`, `wl_get_camera_position` / `wl_get_camera_rotation`,
    `wl_get_ui_scale`, and `wl_set/get_object_float_option`) so every engine
    value in and out round-trips through float32, like the real game.
- `tests/test_all.lua` checks: projection vs the pinhole formula, edge
  intersections, vertex counts 3–8, near plane (points 1e-9 from it), far
  plane, orthographic, bow-tie input, camera-corner scenes vs ray casting,
  N-gons (3, 5, 6, 8, 12 points; max frames 6 for a 12-gon), geometry
  (every frame contains the polygon, every edge covered, intersection equals
  the polygon; pixel sampling: 0 missing, 0 extra pixels), transform
  round trips in all 4 modes, UMG order and pivot, relative chain exact
  (≤ 1e-6 px), absolute-as-local shown wrong, content layer back to identity,
  UI scale/pivot/base variants, `portal` on the fake engine, the box pool (a
  fixed pool of `points + 4`, an identity spare proven to cut nothing —
  the emulated chain still equals the polygon and the image affine still
  equals the identity —, reshape up and down with the spawn counter frozen,
  the write count per frame, `pool_too_small` reported without creating
  props, and a POOL REBUILD after a point-count change returning the boxes the
  old shape used to identity), the named scenes through `portal.update` with float32 engine inputs,
  and the bound `frame_count <= pool_for_points(#points)` over 1,500 random
  scenes (worst observed: 5 boxes for 4 points).
- `tests/sandbox_check.lua` runs `dist/game_bundle.lua` with the sandbox's
  missing functions removed, then all named scenes, `WF.portal.apply` on the fake engine,
  and the restore check (parent scale 2 → image scale 0.500).
- `tools/make_examples.lua` — writes `examples/<case>.svg` (viewport,
  polygon, frame parallelograms, recomputed intersection) and
  `.txt` (the solve summary and the 7 options per frame + image).
- `docs/frame_schema.svg` — hand-made schema used in `DOCUMENTATION.md` § 1:
  panel A the 3D frame and the camera rays, panel B the screen projection with
  the two strips, panel C two nested boxes whose intersection is the polygon
  (the quadrilateral case). Keep it in sync if the decomposition wording changes.

Example: run one named scene offline, exactly as `make_examples` does:

```lua
package.path = "src/?.lua;tests/?.lua;" .. package.path
local cases = require("cases")
local main  = require("main")
for _, c in ipairs(cases.named_cases()) do
  local r = main.solve{ points = c.points, camera = c.camera,
                        projection = c.projection, viewport = { width = 1920, height = 1080 } }
  print(c.name, r.status, r.vertex_count, r.frame_count)
end
```

## 8. Building the game bundle

`tools/build_bundle.lua` (run from the project root) concatenates the modules
in dependency order into `dist/game_bundle.lua`, wraps each in
`__mods[name] = function() … end`, installs a local `require`, and exposes
`WF = { vector = …, matrix = …, …, portal = …, main = … }` (`WF.portal.update`
is the in-game loop; there is no `unreal_adapter` any more).
No `require`, `load` or `io` is executed in the game; the build tool uses `io`
on the build machine only. Rebuild after any source change and re-execute the
bundle in the game once.

## 9. Conventions when extending the code

- Error style: every public function returns `nil, { code = …, message = … }`
  on failure; codes are the list in `DOCUMENTATION.md` § 6. A new code must be
  added there.
- Geometry is in screen pixels, positive (clockwise on screen) orientation;
  half-plane inside is `nx·x + ny·y + c ≥ 0`.
- Never write absolute transforms into a child box; only the relative
  `G_k`, recomposed from the decoded options.
- Never delete a chain box because the current shape needs fewer of them: the
  pool (`points + 4`) is created once and a spare receives `IDENTITY_PARAMS`.
  Spawning is the expensive operation, a constant write is not; the only deletes
  are a shrinking pool (fewer points) and `remove_chain`.
- Hot loops (clipping, frame solving) use plain arithmetic, not vector calls.
- Only `portal.lua` may name a `wl_*` function: it is the single engine seam, and
  the tests replace that one boundary with the fake engine. `main`, `vector` and
  the geometry modules must stay free of any `wl_*` name — no load-time existence
  checks, no rebinding of library functions to engine ones.
- Tolerances are constants on the module table (`VERIFY_TOL`, `SNAP_EPS`,
  `CONTAIN_TOL`, …), not literals in code.
- After source changes: `lua tools/build_bundle.lua && lua
  tests/sandbox_check.lua && lua tools/make_examples.lua`, then update the
  `README.md` status line and `docs/test_results.txt` from a test run.
