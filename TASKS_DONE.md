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

- [ ] 1. Fix the case when the plane partially goes behind the camera (look very close to one corner with the other 3 points behind the view): the cut becomes a triangle that does not fill the rest of the screen.
- [ ] 2. Upscale the solution to N >= 3 points (5, 6, ...). Estimate the complexity against the current implementation; if similar, implement. Reuse existing objects: create the needed UI Vertical Boxes or remove the ones no longer needed.
- [ ] 3. Check whether deleting UI Layer leaves it unrestored with the boxes. Search/create a UI layer with a more unique name like "Portal UI Layer". For several portals use wl_get_object_below to search only inside a unique parent, or pass the UI Layer object name to run_in_game.
- [ ] 4. Portal visibility (player behind a wall looking towards the portal): raytracing towards the points vs a trigger zone to hide/unhide. Give an opinion.
- [ ] 5. README "Not verified yet: the real render (TASK 10.4)" is out of date (tested live, works with FOV 90). NOTES.md is no longer needed, so remove the mentions of it from README.
- [ ] 6. Initialize RenderWidth and RenderHeight with the screen size when the UIRenderTarget is created.
