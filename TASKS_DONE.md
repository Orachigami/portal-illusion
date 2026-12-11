# Done tasks

Tasks are taken from `TASKS.md`, moved here, and marked when finished.
`TASKS.md` is emptied after every pickup.

Format: `- [x] <task>` (done) / `- [ ] <task>` (in progress or blocked, with a note), grouped by pickup time.

## 2026-12-03 19:38

- [x] Test task: Create file hello.txt with "Hello world" inside

## 2026-12-03 21:32

- [x] Look at the picture task_001.png (game bundle fragment on the left, bundle execution on the right): what went wrong?
  - Answer: `run_in_game` reported `object 'point_001' not found`, but `wl_get_object("point_001")` from the
    calling prop works. The object exists; the bundle could not *call* `wl_get_object`. The adapter looked the
    game functions up as `_G[name]` in the environment of the prop where the bundle was executed ("Lua"),
    not of the prop that calls it ("Lua_001"); there `call()` returned nil + "missing game function"
    (or a pcall error), and `read_points` dropped that message and reported "not found".
  - Fix (src/unreal_adapter.lua, src/main.lua): `run_in_game{ api = _G, ... }` / `restore_image{ api = _G }`
    / `WF.unreal_adapter.set_api(_G)` use the caller's game functions; `run_in_game` first checks that all
    required `wl_*` functions are reachable (`missing_game_functions` with the list, `check_api()`);
    engine errors are reported as `engine_error` with the original message instead of "not found".
    Tests 7007/0, bundle rebuilt, sandbox check passed.
  - Retry in Lua_001: `local r = WF.main.run_in_game{ api = _G, point_names = {...}, projection = {...}, prefix = "PRJ_" }`.
    If it still fails, the printed message now names the real cause.

## 2026-12-03 21:47

- [x] I executed the code you suggested in the last task report. The result is task.png. Important info: any global lua context is shared among all scripts
  - Answer: since globals are shared, my previous guess (different `_G` per prop) was wrong; `api = _G`
    changes nothing. task.png shows that ALL 16 `wl_*` functions are reported missing, while task_001.png
    showed `pcall(_G["wl_get_object"], "point_001")` working. So the functions exist but are not of Lua
    type "function": they are C++ bindings (callable userdata/table with `__call`). The adapter checked
    `type(f) ~= "function"` and rejected them — the same check caused the original "point_001 not found".
  - Fix (src/unreal_adapter.lua): a game function is accepted if its type is function, userdata or table;
    pcall reports anything that is not really callable. New `WF.unreal_adapter.api_types()` prints the
    type of each function. Test with callable-object bindings added; tests 7011/0, bundle rebuilt,
    sandbox check passed. `api = _G` is no longer needed (harmless if passed).
  - Retry: re-execute dist/game_bundle.lua, then run the same `WF.main.run_in_game{...}` call.
    If anything fails, also `print(WF.unreal_adapter.api_types())` and send the output.

## 2026-12-03 22:39

- [x] Use UIRenderTarget prop instead of UIImage. Same properties except the color (leave default white). WidthOverride -> RenderWidth, HeightOverride -> RenderHeight. Keep the ReferenceCamera option untouched (do not use it). URL option no longer needed.
  - Done (src/unreal_adapter.lua): content layer `PRJ_IMG` is spawned as `UIRenderTarget`; same 7 transform
    options + alignment; `RenderWidth`/`RenderHeight` written as integers (rounded) instead of
    `WidthOverride`/`HeightOverride`; color is never written unless `color` is passed explicitly (default red
    tint removed); `ReferenceCamera` and `URL` are protected — never written, even if passed in `image_options`.
  - Note: an existing `PRJ_IMG` that is still a UIImage is reused by name. Delete it once
    (`WF.unreal_adapter.remove_chain("PRJ_")`) so the next run spawns a UIRenderTarget.
- [x] Set visibility to false when all points are behind the view.
  - Done (src/main.lua, src/projection.lua, src/unreal_adapter.lua): when every point is behind the camera,
    `run_in_game` returns `not_visible` with `behind_camera = 4`, calls
    `wl_set_object_visibility(PRJ_1, false, true)` (recursive: boxes + render target) and sets `result.hidden = true`.
    The next successful apply makes the chain visible again. A rectangle that is merely off to the side
    (not behind) is reported as `not_visible` but not hidden — tell me if that case should hide too.
  - Tests 7026/0 (render target options, protected options, hide/show), bundle rebuilt, sandbox check passed.
    Not verified in the game.

## 2026-12-03 23:32

- [x] (Not related to the repository topic) Images: before.png (before filtering), after.png (after), params.png (possible image alterations); screenshots from a 3D world, some parameters may affect distant objects more or less. What parameters maximize similarity? Answer in IMAGE_TASK.md — done: see IMAGE_TASK.md. Color Grading Saturation ~1.1, Gamma ~0.93, Contrast ~1.05, Gain ~0.94, everything else unchanged; the remaining difference is a slight softening (not motion blur), not a distance effect.

## 2026-12-04 16:32

- [x] 1. Fix the case when the plane partially goes behind the camera (look very close to one corner with the other 3 points behind the view): the cut becomes a triangle that does not fill the rest of the screen.
  - Cause: the near clip plane was 10 cm (the UE default). The portal is a UI cut-out, not renderer geometry,
    so everything in front of the eye must count. When the camera is closer than ~10 cm to the portal plane,
    the 10 cm plane cut off most of the visible part, which left the small triangle.
  - Fix (src/projection.lua, src/main.lua): the default near plane is now 0.01 cm (`projection.DEFAULT_NEAR`).
    Clipping is still done in homogeneous space, so the division stays safe.
  - Test: camera 0.5–30 cm from the plane next to a corner, 3 points behind it, several angles.
    The cut now matches ray casting with 0 % mismatch; with the old 10 cm plane the mismatch was up to 80 %.
  - If you pass `projection = {...}` yourself, drop `near = 10` (or set `near = 0.01`).
- [x] 2. Upscale the solution to N >= 3 points (5, 6, ...). Estimate the complexity against the current implementation; if similar, implement. Reuse existing objects: create the needed UI Vertical Boxes or remove the ones no longer needed.
  - Estimate: small compared with the project. Clipping, decomposition and the box solver already handled any
    convex polygon (a clipped rectangle has up to 8 vertices). Only the input check (exactly 4 points) and the point
    lookup were tied to 4. So it is implemented.
  - Done: N ≥ 3 coplanar points (up to 64) in any order. Non-convex input, where a point lies inside the others,
    gives `invalid_points`. `run_in_game` finds `point_001`, `point_002`, … automatically while they exist
    (or use `point_names` / `point_prefix` / `points_parent`).
  - The chain is resized on every call: missing boxes are spawned, surplus ones deleted, existing ones reused.
  - Tests: 3/5/6/8/12-gons on random cameras are exact and match ray casting. Box counts: at most 2 for a
    triangle, 3 for 5–6 points, 4 for 8 and 6 for 12.
- [x] 3. Check whether deleting UI Layer leaves it unrestored with the boxes. Search/create a UI layer with a more unique name like "Portal UI Layer". For several portals use wl_get_object_below to search only inside a unique parent, or pass the UI Layer object name to run_in_game.
  - Checked: yes, it was not restored. With the layer missing, `ensure_chain` stopped with `missing_layer`.
  - Done: each portal has its own layer, `opts.layer` (default **"Portal UI Layer"**). It is found by name, or
    spawned as a `UILayer` when missing. Boxes and the render target are searched only below it with
    `wl_get_object_below`.
  - Found objects are cached per layer + prefix and re-checked with `wl_is_object_valid`. After the layer is
    deleted, the next call spawns the layer and the whole chain again (it may take a few frames because of the
    spawn quota).
  - Several portals: give each one its own `layer` (and `points_parent` for its points); the same prefix is fine.
    `set_chain_visible`, `remove_chain` and `restore_image` also take `{ layer = ... }`.
  - Note: the old chain under "UI Layer" is no longer used. Remove it once with
    `WF.unreal_adapter.remove_chain("PRJ_", { layer = "UI Layer" })`, or pass `layer = "UI Layer"` to keep using it.
  - Not tested live: whether a freshly spawned UILayer needs any option set to show up.
- [x] 4. Portal visibility (player behind a wall looking towards the portal): raytracing towards the points vs a trigger zone to hide/unhide. Give an opinion.
  - Opinion: use a **trigger zone as the main switch**, and maybe a small ray check inside it. Ray checks alone are not enough.
    - The UI cut is always drawn on top of the scene. So the only honest choices are "show the whole portal" or
      "hide it"; partial occlusion (a wall covering half the portal) cannot be shown either way.
    - Rays to the 4 corners give wrong answers in both directions: all corners hidden while the middle is visible
      (your example), or all corners visible while a pillar covers the middle. Making that reliable needs a grid of
      rays across the portal every frame, which is the expensive path.
    - Trigger zones are cheap, deterministic and set by the level designer: "portal visible from these rooms".
      Outside the zone, hide the chain and skip `run_in_game` entirely, which also saves the per-frame cost.
  - Suggested combination:
    1. Zone enter/leave toggles the portal and the per-frame update.
    2. Inside the zone, optionally a few rays (corners + centre + edge midpoints, aimed slightly in front of the
       plane) every 5–10 frames. Treat the portal as visible if any ray is free, and add a short delay before
       hiding to avoid flicker.
    3. Also hide when the camera is behind the portal plane (one-sided portal): one dot product, no rays. I can add
       this to `run_in_game` if you want it.
- [x] 5. README "Not verified yet: the real render (TASK 10.4)" is out of date (tested live, works with FOV 90). NOTES.md is no longer needed, so remove the mentions of it from README.
  - Done: README now says the current version was tested live with FOV 90 and works. The "Not verified yet
    (TASK 10.4)" block and every mention of NOTES.md are removed (also in the code comments). The "what is
    verified" section is updated, and the 2026-12-04 changes are marked as not yet tested live.
- [x] 6. Initialize RenderWidth and RenderHeight with the screen size when the UIRenderTarget is created.
  - Done: when the `UIRenderTarget` is spawned, `RenderWidth`/`RenderHeight` are set at once to
    `wl_get_screen_width()`/`wl_get_screen_height()` (also in `restore_image`). After that they are written only
    when the value changes, not every frame. An existing render target keeps its size. Tested on the fake engine.
- Common: tests 7307/0 (`docs/test_results.txt`), bundle rebuilt (`dist/game_bundle.lua`), sandbox check passed,
  examples regenerated. Not verified in the game yet.

## 2026-12-04 17:32

- [x] 1. Refactoring: do not look up game functions by string name; the global context is shared, so call the actual functions.
  - Done (src/unreal_adapter.lua): every game function is now called directly (`wl_get_object(name)`, …).
    The string lookup (`call("wl_...")`, `G()`, `set_api`, `check_api`, `api_types`, `is_callable`, `REQUIRED`) is removed.
  - Engine errors are not swallowed one by one any more. `main.run_in_game` runs inside one `pcall` and returns
    `engine_error` with the original message (also for a missing function).
  - Tests: the fake engine installs its functions as globals, exactly like the game (`fake.api == _G`).
- [x] 2. Refactoring notice: vector.v2/add2/sub2/scale2/dot2/cross2/len2/norm2 match wl_make_vector / wl_vector_add / wl_vector_subtract / wl_vector_multiply / wl_vector_dot / wl_vector_cross / wl_vector_length / wl_vector_normalize (z = 0 for 2D); same for 3D. Own implementations may stay as mocks for tests.
  - Done (src/vector.lua): in the game, v2/v3, add, sub, scale, dot, cross, len, norm, dist and lerp (2D and 3D)
    call wl_make_vector / wl_vector_add / _subtract / _multiply / _dot / _cross / _length / _normalize / _distance /
    _lerp. 2D vectors get z = 0; cross2 takes the z of wl_vector_cross. Zero vectors still give nil from norm
    (checked before wl_vector_normalize).
  - Pure Lua is used outside the game, kept as `vector.lua_impl`, and used as the mocks in the tests
    (`cases.install_vector_mocks`). `WF.vector.use_game_functions(false)` switches back if needed.
  - Precision check: with mocks that round every result to float32 (in case the engine uses floats), the internal
    containment check failed on 7 of 9 scenes. That check was stricter (1e-6 px) than the final self-check (1e-3 px),
    so it is now 1e-3 px too (`parallelogram.CONTAIN_TOL`). After that: all named scenes and 2,000 random scenes give
    the same outcome as pure Lua, with a worst error of 5.5e-5 px.
  - Note: few vector calls are on the hot path (clipping and the frame solver use plain arithmetic), so the extra
    C++ calls should not cost much. Not measured in the game.
- [x] 3. Passing api = _G is redundant: the global context is shared between all scripts in the game.
  - Done: the `api` option is removed from `run_in_game` and `restore_image`, and from the README. Passing it does nothing.
- Common: tests 7323/0 (`docs/test_results.txt`), bundle rebuilt, sandbox check passed. Not verified in the game yet.

## 2026-12-10 14:15

- [x] Refactoring (REFACTORING.md): the in-game path becomes the real path, the adapter becomes a test-only
  seam, and the bundle does no load-time function checks or reassignments.
  - Done 1 (src/unreal_adapter.lua → src/portal.lua, src/main.lua): the per-frame loop is `portal.update(opts)`
    (`WF.portal.update{ layer = ..., prefix = ... }`), `portal.apply(result, opts)` validates the result and
    then writes the chain; the loop body and the point discovery are local to `portal`. `main` lost
    `run_in_game`, `run_in_game_unprotected`, `apply` and `discover_points`, so it is geometry only
    (`solve` / `reconstruct` / `restore_image` / `validate_result` / `plane_state`), names no `wl_*`
    function and never requires `portal`. `main.apply` is gone — the only write path is `portal.apply`.
  - Decision: no `run_in_game` alias is shipped. The game prop code has to call `WF.portal.update` in the
    same step in which the rebuilt bundle is re-executed (not done here: no live game run).
  - Done 2 (src/vector.lua): `GAME_FUNCTIONS`, the `lua_impl` re-export, `bind_game`, `use_game_functions`,
    the load-time call and `using_game_functions` are removed — pure Lua is the single vector implementation,
    and the header comment says so. `atan2`, `to3` and all 2D/3D ops stay.
  - Done 3 (tools/build_bundle.lua): module order `vector … frame_solver, portal, main`; `WF.portal` replaces
    `WF.unreal_adapter`; header comment names `WF.portal.update(opts)`. `dist/game_bundle.lua` rebuilt (92292 bytes).
  - Done 4 (tests): `tests/test_all.lua` imports `portal`; the old calls became `portal.apply(res, {...})` and
    `portal.update({...})`, and the "game functions bound as callable objects" test now exercises the `portal`
    path against the fake engine. The "vector: game wl_vector_* backend (mocked)" test and `cases.install_vector_mocks`
    are removed; the float32 coverage is replaced, not dropped: `cases.float32_engine()` rounds the engine's real
    inputs and stored values (`wl_get_object_position`, `wl_get_camera_position` / `wl_get_camera_rotation`,
    `wl_get_ui_scale`, `wl_set/get_object_float_option`) and every named scene runs through `portal.update` —
    all 9 solve (worst self-check 2.8e-5 px, worst frame-corner error 7.2e-13 px, worst error from the options
    the engine really kept 6.3e-5 px, inside `VERIFY_TOL = 1e-3` / `max_corner_error = 1e-4`).
    `tests/sandbox_check.lua` uses `WF.portal.apply(r, { prefix = "SB_" })`.
  - Done 5 (docs): `DOCUMENTATION.md` (every use renamed, § 5 is now "All `portal.update` options", the
    `prev_camera` example calls `WF.portal.read_camera()`, plus a "Renamed 2026-12-10" note in § 3 Step 1),
    `DEVELOPER.md` (layout, bundle order and the `portal` ↔ `main` direction, § 5 module list with the new
    "Loop:" entry, § 6 has no vector functions, § 7 the float32 engine mock, § 9 the single-engine-seam
    convention), `README.md` (layout, "Vector math", the "In the game" snippet, the verified section). New
    results in `docs/test_results.txt`; the old LuaJIT record, including the 5.5e-5 px vector-mock line, stays as
    history.
  - Common: tests 7343/0, bundle rebuilt, sandbox check passed, examples regenerated. Nothing was run in the
    game; the live entry point is now `WF.portal.update`.

## 2026-12-10 16:05

- [x] Fixed box pool: create every UIVERTICALBOX the point array can ever need once, and write the identity transform into the spares instead of deleting them (prop creation is heavy, transforming to default values is not).
  - Plan first (context was limited): PLAN_BOX_POOL.md. Decisions from the questions: the pool size is derived only (no option), oversubscription is a hard error, and spares are reset only when they were used before.
  - Bound: one box consumes >= 1 strip, strips <= edges of the clipped polygon, a convex polygon gains <= 1 vertex per clip plane (X, Y, near, optional far), so boxes <= points + 4. Measured over 1,435 random 4-point scenes: 8 clipped vertices is reached, the deepest chain ever needed was 5, hence a pool of 8 for 4 points, usually 3 spares.
  - src/portal.lua: portal.IDENTITY_PARAMS and portal.pool_for_points(n) = n + 4; ensure_chain(prefix, pool, opts) nests prefix1..pool with the render target under the deepest box that exists (chain.partial while the ~3 spawns per chunk quota fills the pool, so the portal works from frame 1); a freshly spawned box gets IDENTITY_PARAMS at creation; boxes are deleted only when the pool shrinks (fewer points) or by remove_chain.
  - apply_chain derives the pool from result.diagnostics.point_count (stores result.pool_size), writes IDENTITY_PARAMS with write_params (no read-back) into exactly the boxes the previous apply used and this one does not (chain.used), and returns the new code pool_too_small before creating any prop if a solve asks for more boxes than the pool.
  - Steady state: 7 writes per used box plus 7 for the image, 0 per spare. A reshape 2 -> 1 -> 2 boxes spawns nothing; the test asserts fake.spawned stays frozen.
  - Tests: chain_ok(fake, layer, prefix, frames, pool) checks nesting, IMG under box pool, nothing above the pool and every spare at identity; the "surplus box removed" assertions became "spare exists at identity"; remove_chain returns pool + 1. New tests: an identity spare proven to cut nothing (whole-pool emulation: the region equals the polygon and the image affine equals the identity), reshape up and down with the spawn counter frozen and the per-frame write count checked, pool_too_small without creating props, and the bound over 1,500 random scenes. 8852/0, sandbox check passed, bundle 97178 bytes, examples regenerated.
  - Not run in the game: expect spawn_quota in the first ~3 frames while the pool fills; the in-game prop script still has to move from WF.main.run_in_game to WF.portal.update.
  - Incident: a line-ending fix used f:read(), which in Lua 5.3 reads ONE line, and truncated src/portal.lua to 62 bytes. The file was rebuilt from the baseline src/unreal_adapter.lua and src/main.lua at commit e873431 (the two sources portal.lua was assembled from) plus the pool changes; read() needs an explicit mode, use f:read("c", size) after seeking the length.

  - 2026-12-10 18:20 (+01:00): the user ran this build in the live game and confirmed it, so the refactor and the box pool are no longer "not verified live"; README.md and DEVELOPER.md updated accordingly. No measurements came out of that run, so the tolerances in docs/test_results.txt remain offline evidence.

## 2026-12-10 20:56

- [x] Batch A of PLAN_CROSSING.md (section B): the crossing verdict in `main` — pure geometry, no state, no `wl_*`. `portal.update` behaviour is unchanged; nothing is wired into the loop yet.
  - The reported bug: `crossed` is a sign test against an INFINITE plane (main.lua:52 before this batch), so walking past the side of a portal fires a teleport candidate. Reproduced in a test: 8 portal widths to the side, `plane_state.crossed == true`, `cross_test.verdict == false`.
  - `main.plane_state` also returns `step`, `hit`, `t`, `normal`, `front_to_back`. `hit`/`t` exist whenever the SEGMENT crosses, so also inside the dead zone; `front_to_back` follows the normal, whose sign follows the point order, so the side convention stays with the caller.
  - `eps` is now `max(PLANE_EPS * portal size, FLOAT_EPS * |camera coordinate|)` with `main.FLOAT_EPS = 1e-7`: the engine hands positions in single precision, so a 5 cm portal near 1e5 cm had a 0.005 cm dead zone, finer than that coordinate can resolve, and a camera standing still flapped sides. Proven both ways: 20 jittered frames fire 0 with the floor, 20 without it (`main.FLOAT_EPS = 0`).
  - `main.cross_test(points, camera, prev_position, projection_opts, viewport, opts)` = `crossed AND inside AND covers_viewport`. `inside`: `polygon.inside_distance` of the hit point in the portal's own plane; the basis is right-handed about the normal (`u x v = normal`), the same construction `projection.cyclic_order` sorts the points with, so the 2D winding is the one `polygon.halfplanes` expects — the margin is reported (`hit_margin`, negative outside), so a caller can require that the PLAYER fits, not just the point. `coverage`: project the aperture from a camera `main.COVER_BACK` (0.25, or `opts.cover_back`) of the portal size BEFORE the crossing point, with the current rotation, then compare the clipped area with the viewport (the same equality `fills_screen` uses) and the screen centre. Never sampled on the plane: the projection there is degenerate and the crossing frame is usually an edge-on sliver.
  - Counterexample the exact test catches and the screen-height heuristic does not: a 10 cm wide, 20 m tall strip — `inside` true, `center_inside` true, `covers_viewport` false, so no teleport. Roll 45 deg over a square aperture: `verdict` true. Looking away: `coverage_error == "not_visible"`.
  - Not this batch: `plane_moved`, `last_sign`, the callbacks, `cross_mode`, arbitration (batches B and C). A teleport segment still passes geometry and `step` (2010 cm) is reported for the caller to gate on.
  - 44 new checks: 8896/0 offline, sandbox check passed, `dist/game_bundle.lua` rebuilt at 104331 bytes, `docs/test_results.txt` record added. Nothing was run in the game.

## 2026-12-10 21:54

- [x] Batch B of PLAN_CROSSING.md (sections D, G, part of H): the crossing decision is wired into `portal.update` with per-portal state; batch A's geometry is unchanged apart from `portal_size`.
  - `portal.cross_state` is keyed `layer .. "|" .. prefix`, the same key the box cache uses, and carries `frames`, `last_sign`, `cooldown`, `cross_frames`, `prev_camera`, `last_fullscreen`. `clear_cache()` and `remove_chain` drop it; `portal.reset_plane(prefix, opts)` drops one portal's state, at the cost of one frame in which nothing can fire.
  - `on_plane_cross` keeps its RAW meaning (the sign change, decided before projection, so it still works in an edge-on sliver frame); `on_cross` is the accepted crossing. `cross_mode` = `"aperture+cover"` (default) / `"aperture"` / `"plane"`, the last one restoring exactly the old trigger.
  - The candidate test is `(crossed OR side_changed) AND inside AND covers_viewport`: the stored DEFINITE side replaces the frame-pair sign test, so a camera that stalls in the dead zone and then pushes through fires while `crossed_plane` stays false. `main.cross_test`'s `verdict` is deliberately not used here, because it embeds that pair test; `cross_candidate` is reported so a caller can see a candidate the state refused.
  - Refusals, each named in `cross_suppressed`: `portal_moved` (the frame that moved the point props - stored camera and side dropped, re-anchored), `cooldown` (`cross_cooldown = 1`, the frame after a fire), `step_span` (a step above `max_step`, default 4 x portal size - a segment that spans a player teleport is not a walk; `plane_step` is reported either way), `storm` (more than `cross_limit` accepted crossings inside `cross_window` frames, which also sets `cross_storm`).
  - Fullscreen edges: `on_fullscreen` fires ONCE when the image STARTS covering the screen, the new `on_fullscreen_exit` ONCE when it stops, so one pass cannot teleport repeatedly. An error frame sets no edge, because it carries no MEASURED coverage.
  - Result fields added: `plane_distance`, `camera_on_plane`, `crossed_plane`, `plane_step`, `cross_candidate`, `cross_fired`, `cross_mode`, `cross_suppressed`, `cross_storm`, `fullscreen_enter`, `fullscreen_exit`. `prev_camera` became an override of what the loop remembers.
  - The crossing is decided before `main.solve` on purpose: the frame in which the camera passes the plane is usually `not_visible`, and it still has to fire - the test asserts both facts on the same frame.
  - 36 new checks: 8932/0 offline, sandbox check passed, `dist/game_bundle.lua` rebuilt at 115934 bytes, `docs/test_results.txt` record added. Nothing was run in the game; the two live questions in PLAN_CROSSING.md (does `wl_get_camera_position()` update in the same frame as the teleport, does `wl_set_object_visible` take effect in the frame it is written) stay open.

## 2026-12-11 00:50

- [x] Batch C of PLAN_CROSSING.md (section H, all three parts): the fullscreen latch gets a band, and the COMMIT band writes the pool.
  - `main.solve` now reports coverage as numbers as well as the boolean: `cover_area` (px^2) and `cover_ratio` (clipped aperture area over viewport area). `fills_screen` is unchanged, so nothing that used it changed meaning.
  - H-1 hysteresis: the latch ENTERS at `opts.cover_enter` (0.999) and EXITS at `opts.cover_exit` (0.995), both tested against `cover_ratio`. One threshold is what flapped: `FULLSCREEN_TOL = 1e-6` makes `fills_screen` one hair wide, and a camera walking near the aperture edge crosses that hair every frame. The test walks 1.0 / 0.997 / 0.99 / 0.998 / 0.9995 and gets ENTER, HOLD (while `fills_screen` is already FALSE - that is the band), EXIT, nothing, ENTER: 2 ENTERs and 1 EXIT where a boolean latch would have produced 3 and 2. `cover_exit` must stay below `cover_enter`.
  - H-2 COMMIT: `portal.commit_chain(prefix, opts, pool)` writes `portal.IDENTITY_PARAMS` into EVERY pool box and into the render target, so the chain's intersection is exactly the viewport rect and no sliver of the real world is possible at either edge. `portal.update` calls it INSTEAD of `portal.apply` on every frame where the latch is closed: the solve still runs (it is what decides the EXIT edge) and its shape is not written. Costs writes, not spawns - the pool already exists - which is the payoff of the box-pool work. `opts.commit_fullscreen = false` keeps the latch's callbacks and fields but writes the solved shape.
  - H-3 stands: the teleport stays at the ENTER edge; the EXIT edge is only where the illusion ends.
  - New lever, needed because the EXIT edge cannot end a COMMITTED illusion (a COMMITTED chain keeps measuring full coverage): `portal.uncommit(prefix, opts)` writes the real shape on the next frame, and the latch ENTERS again on the frame after, firing `on_fullscreen` once more.
  - While COMMITTED, an all-behind frame does NOT hide the chain (an identity chain has no stale picture, it IS the illusion); `on_behind` and `result.behind` still fire. `portal.style_image` still runs, so `color` / `image_options` keep working.
  - State changes: the `last_fullscreen` field became `fullscreen_committed` (plus `force_apply` for `uncommit`), and `portal.reset_plane(prefix, opts)` now clears only the plane half (prev_camera, last_sign, cooldown, cross_frames) so moving a portal does not end an illusion. Error frames report `fullscreen_committed` and `fullscreen_enter/exit = false`, and a COMMITTED frame sets `result.pool_size` itself because `apply_chain`, which usually sets it, is skipped.
  - 31 new checks: 8963/0 offline, sandbox check passed, `dist/game_bundle.lua` rebuilt at 124918 bytes. Nothing was run in the game; the write cost of a COMMITTED frame (all pool boxes, verified unless `verify = false`) is measured offline only.

## 2026-12-11 11:45

- [x] Batch D of PLAN_CROSSING.md (section J): the arbitration pass, `portal.update_all({ portals = { ... } })`.
  - The frame is now three halves, because ownership is global per frame and a per-portal call cannot decide it: `measure_portal` (points, solve, what the frame says - no callback, no write), `arbitrate` (who owns the picture), `finish_portal` (the state rules, the edge, then the write or the hide). `portal.update` is the single-portal case, so nothing a single-portal caller used changed.
  - `crossing_read` is the read-only half of the crossing decision (side, candidate, state suppression); `accept_cross` recomputes the same values and advances the state, including for a blocked portal. Which side the camera is on is a fact, only the firing is a decision, so a loser still keeps its state and its latch.
  - J-1 candidate: full coverage from the CURRENT camera, plane strictly in front, nothing behind the eye, and `depth = |distance|`. The nearest candidate wins. A portal that covers nothing is not a candidate - it draws its own shape, which is what a window is - and a portal behind the camera can never win even when its `|distance|` is the smaller one.
  - J-4 as implemented: ownership is sticky inside `arbitrate_band` (20 cm) - the challenger must be nearer by MORE than the band. J-1's ambiguity is a separate decision: inside the band the picture is still decided (the recorded owner draws) but the teleport is refused for every candidate (`ambiguous_portal`), because nobody can know which aperture the player would pass through. A frame can have both a winner and an ambiguity.
  - The crossing frame belongs to the portal being crossed, whatever its coverage measures: on that frame the camera is past its plane, so coverage cannot see it. Without that rule a covering portal elsewhere would take exactly the frame where the crossing fires - which is the wrong-image case you described.
  - J-2: the loser is hidden with one `set_chain_visible` call, not with identity writes, and only candidates can be blocked. Its edge is still computed so its latch does not get stuck; a portal that has never drawn has no chain, so it reports `hidden = false` honestly. `st.arbitration_hidden` remembers it, so a loser that wins again is shown before anything else.
  - J-3: only the owner's callbacks run; every blocked portal reports `suppressed_by = "<winner>"`. New result fields: `covers_screen`, `owns_screen`, `depth`, `ambiguous_portal`, `suppressed_by`. `portal.update_all` returns the per-portal results plus `winner`, `candidates`, `ambiguous`, `hidden_by`, `group`, `band`.
  - J-0 finished: `reanchor = true` re-anchors EVERY portal of the group on the frame after a player teleport, and applies to all portals, not only the one passed through. `portal.ownership` is state, so `clear_cache()` drops it and `remove_chain` drops the record naming the portal it removes.
  - 53 new checks (7 tests): 9016/0 offline, sandbox check passed, `dist/game_bundle.lua` rebuilt at 137856 bytes. Nothing was run in the game. Two live questions stay open: whether `wl_set_object_visible` lands in the frame it is written, and whether `wl_get_camera_position()` updates in the same frame as the teleport.


## 2026-12-11 12:55

- [x] Batch E of PLAN_CROSSING.md (section I): the reverse crossing band and the direction report.
  - I-1: `result.cross_front_to_back` is reported on every frame whose segment passed the plane (nil otherwise). Nothing is filtered: the plane test stays symmetric, the caller maps forward to side B and backward to side A.
  - I-3: `opts.cross_band` (cm, default 0 = rule off, because the depth a teleport leaves the player at is your number, not an epsilon). A crossing that FIRES arms the band on the side it left the camera on and resets the reach to that frame's depth; later frames deepen the reach to the deepest `|distance|` seen on that side; a candidate that comes BACK from the armed side is refused while that reach is under the band, reported as `cross_suppressed = "cross_band"` with `cross_reach` beside it. `portal_moved`, `reanchor` and `portal.reset_plane` drop it with the rest of the plane half.
  - Found while writing it: the band is ONE-DIRECTIONAL. It blocks the pass back, never a second pass in the same direction, so an alternating boundary jitter still fires every other frame and ends as `cross_storm` - the storm bound is still the thing that holds it, and the suite asserts both facts.
  - The reach is a measurement, so it accumulates even for a portal blocked by arbitration: which side the camera is on is a fact, only the firing is a decision (batch D's rule, kept).
  - I-2 stays a caller rule (the reverse teleport is the negated offset the caller stored) and item 16 is deliberately NOT in the suite: that round trip is the caller's arithmetic, not the seam's. I-4 (`opts.player_position`) is NOT implemented: which reading of "keeping camera position" is true is a live question, and `update_all` reads ONE camera for the whole group, so a per-portal player position is a different shape of input.
  - 14 new checks (2 tests): 9030/0 offline, sandbox check passed, `dist/game_bundle.lua` rebuilt at 141592 bytes. Nothing was run in the game. A caveat the suite does not cover: a band deeper than the depth your teleport leaves the player at makes that portal one-way, which is the second reason the default is 0.

## 2026-12-11 15:35

- [x] Batch F of PLAN_CROSSING.md: section J-5 executed (the portal travels) and section I-4 closed by the same decision.
  - Your decision, kept verbatim in the plan: "It is better to move the portal. Introduce a new argument for offset when conditions are met then apply that offset vector to all portal points. However this functionality must be toggleable in case the user will want a one end portal." So `opts.portal_offset = {x,y,z}` (cm) plus `opts.move_portal` (default true, false = the one-end portal with the vector still configured). And for I-4: "Camera position is superior. Only camera allows us to determine conditions of teleportation." So `opts.player_position` is not coming at all, and § I-4 is closed, not deferred.
  - `portal.move_points(names, offset, opts)` (portal.lua:257-299): every point prop is resolved BEFORE the first write, then `wl_set_object_position(prop, x, y, z)` per point, each read back and compared at the single-precision floor (`pos_tol` = 4 x FLOAT_EPS x |coordinate|; one float32 ulp at 1e5 cm is 0.008 cm). An offset that is not three finite numbers writes NOTHING (`portal_move_error = "invalid_offset"`) and does not re-anchor.
  - Wired into `finish_portal` after the callbacks and after the solve, gated on `fired`: a portal that lost the frame (J-3), a candidate whose teleport a near tie refused (J-1), and any crossing the state suppressed leave the props alone. Reported as `result.portal_move = {points, offset, verified, max_error}` and `portal_reanchored`; `portal.update_all` answers `moved = {names}`.
  - Consequence found while wiring it, and the reason the batch is not a plain option: the SEAM moved the plane, so G-1 stops being only the caller's rule. `finish_portal` drops `prev_camera`, `last_sign`, `band_side`, `band_reach` on the spot. Without that, the frame after a teleport measures a pre-teleport camera against the new plane, and a teleport shorter than `max_step` = 4 x portal size fires a PHANTOM crossing on the plane that just moved. The caller must NOT pass `portal_moved = true` on the next frame after a seam move: it costs a second dead frame.
  - Ordering is not cosmetic: after the callbacks so the caller's teleport is issued before the props jump, and after the solve so the frame still draws the portal the player passed through (the point props are the solve's input, read at the top of the frame; the box chain is not parented to them, so moving points moves nothing that is drawn). A test compares the written box params with the travel on and off and gets them identical.
  - New engine surface: this is the first WRITE the seam makes to props the CALLER owns, which is why the move is verified by read-back like every other write in this file. The official docs give both position calls a Vector overload (`wl_set_object_position(obj, vector)`); it is docs-only here, never called.
  - 57 new checks (6 tests): 9085/0 offline, sandbox check passed, `dist/game_bundle.lua` rebuilt at 148439 bytes. The follow-up fix in the same batch: the offset is SNAPSHOT before the callbacks run, so a caller that negates its own vector table inside `on_cross` (the round trip, one vector flipped per pass) flips the NEXT frame's move and not this one - without the snapshot the caller's negation and the seam's move would fight inside one frame - and a broken `portal_offset` is now reported on every frame, not only on the frame that fires. Nothing was executed in the game. What changed about the open live question: whether `wl_get_camera_position()` returns the post-teleport position in the same frame no longer gates correctness, because the seam re-anchors and hands the next frame no segment at all - it only decides how many frames of the illusion the re-anchor costs.
