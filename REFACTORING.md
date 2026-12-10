# Refactoring plan (design only — not executed)

Goal: the in-game path is the real path; the adapter is a test-only seam. No
load-time function checks or reassignments in the bundle.

---

## A. Rename `run_in_game` and move the loop into `portal`

`main.run_in_game(opts)` reads the camera + points, solves, and writes the UI
every frame — its job is to draw/update the portal, not to "run in game". The
loop moves to `portal.update(opts)` (decision 1, D-2): `main` keeps no game
loop, `portal` owns it. See § C for the full `portal` shape; the in-game call is
`WF.portal.update{ layer = ..., prefix = ... }`.

- **src/main.lua:** delete `run_in_game` / `run_in_game_unprotected` and the
  game-only helper `discover_points` (it calls `find_point` → `wl_*`). Keep
  `plane_state` in `main` (pure geometry over points + camera position, no
  `wl_*`), called from `portal.update`. Update the header comment to
  "solve / reconstruct / restore / validate / plane_state".
- **src/unreal_adapter.lua / src/portal.lua:** header comments that name
  `main.run_in_game`.
- **tools/build_bundle.lua:** header comment line `WF.main.run_in_game(opts)`.
- **tests/test_all.lua:** every `main.run_in_game({...})` call.
- **DOCUMENTATION.md:** all uses, the § 5 title "All `run_in_game` options",
  the `prev_camera` example, the troubleshooting text.
- **DEVELOPER.md:** § 1 layout line, § 5 module list.
- **README.md:** § "In the game" snippet.
- **Deprecation alias:** **not kept** (decision). Clean rename; in-game scripts
  that call `WF.main.run_in_game` by name must be updated at the same time as
  the bundle is re-executed. No `main.run_in_game` alias is shipped.

`TASKS_DONE.md` is a historical log — leave the old names there untouched; add a
new dated entry describing the rename.

---

## B. Drop the game-function checks and reassignment

The only remaining check/reassignment is `vector.use_game_functions` in
`src/vector.lua`: at bundle load it checks that all ten `wl_vector_*` globals
exist and, if so, rebinds `vector.*` to the engine functions
(`bind_game`). The engine `api` existence checks (`check_api`,
`missing_game_functions`, `set_api`, `api_types`) are already gone.

Decision: **pure Lua is the single vector implementation.** The game already
shares one Lua context, so the pure functions run fine in-game; the hot loops
(clipping, frame solving) already use plain arithmetic and never touch the
engine backend. Remove, from `src/vector.lua`:

- `vector.GAME_FUNCTIONS`
- `vector.lua_impl` re-export (see C: the fake engine no longer needs it)
- `bind_game` and `vector.use_game_functions`
- the load-time call `vector.use_game_functions(true)` and
  `vector.using_game_functions`

Keep `vector.atan2` (the game sandbox has no `math.atan2`) and all
2D/3D ops. `vector.to3` stays.

Optional, **only if** using the engine vector math is wanted later: one
explicit `vector.bind_game()` with no existence check, called once by a game
bootstrap. Not part of this plan by default; it is listed to show the seam.

Tests that exercise the current mechanism must change:
- `tests/test_all.lua` "vector: game wl_vector_* backend (mocked) gives the
  same results" (checks `using_game_functions`, `use_game_functions(true)`,
  float32 mocks) — this whole test is removed with the backend.
- `cases.install_vector_mocks` in `tests/cases.lua` is no longer needed; remove.
- **Replace, do not drop, the float32 coverage.** The removed mock rounded
  *vector arithmetic*; the real in-game float32 exposure is the values the
  engine hands us. Add a mock in `cases.lua` that rounds the engine-supplied
  inputs to float32 (`wl_get_object_position`, `wl_get_camera_position` /
  `wl_get_camera_rotation`, `wl_get_ui_scale`, the read-back float options) and
  run all named scenes through `portal.update` on the fake engine; all scenes
  must still solve within `VERIFY_TOL = 1e-3` / `max_corner_error = 1e-4`.
  This tests the true in-game rounding path; the old vector mock tested a
  backend the game will no longer use.

---

## C. Make the adapter test-only

The in-game path currently runs through `unreal_adapter` (`main.apply(result,
adapter, opts)` calls `adapter.apply_chain`; `update_portal` requires
`unreal_adapter`). In the game the adapter only forwards to `wl_*` globals.
In tests, the fake engine installs the same `wl_*` globals into `_G`.

Plan:

1. **Rename `src/unreal_adapter.lua` → `src/portal.lua`** (the game/UI
   integration). The functions keep calling `wl_*` directly as globals
   (they already do). No wrapping of the game functions, no type checks.
2. **`main.apply` is removed from `main`** (decision 1); it becomes
   `portal.apply(result, opts)` with no `adapter` parameter, calling
   `portal.apply_chain` directly. `portal.update` uses `portal` internally.
3. **The fake engine is the test seam**, not an adapter: `cases.fake_engine()`
   installs `wl_*` globals; `portal` runs against them unchanged. No adapter
   module is needed for the game, and none is needed for tests beyond the fake
   engine.
4. **tests/test_all.lua** imports `portal` instead of `unreal_adapter`;
   `main.apply(res, unreal_adapter, {...})` becomes `portal.apply(res, {...})`,
   and `main.run_in_game({...})` becomes `portal.update({...})`. The
   "game functions bound as callable objects" test (setmetatable `__call`) — in
   the game `wl_get_object` is a C++ binding, so a plain call works; the
   callable-object emulation test stays valid against the fake engine, and moves
   to test the `portal` path.
5. **tools/build_bundle.lua** module order: replace `"unreal_adapter"` with
   `"portal"`. The bundle order becomes
   `vector, matrix, polygon_clip, polygon, projection, parallelogram,
   frame_solver, portal, main`. `WF.portal` replaces `WF.unreal_adapter`.
6. **tests/sandbox_check.lua** uses `WF.portal` for `WF.portal.apply(r,
   { prefix = "SB_" })`.

`WF` in-game exposes `main.update_portal`, `main.solve`, `main.apply`,
`main.restore_image`, `portal.remove_chain`, `portal.restore_image`.

---

## D. Additional ideas (optional, listed for choice)

- **Single engine seam:** `portal.lua` is the only module that references any
  `wl_*` global. Keep that invariant; it is the boundary tests replace with the
  fake engine. Nothing else in `src/` should touch `wl_*` (vector.lua will,
  after B, touch none).
- **Single engine seam (decision, chosen):** `main` becomes geometry-only —
  `main.solve`, `main.reconstruct`, `main.restore_image`, `main.validate_result`
  — with **zero `wl_*` knowledge** and no `main.apply` / `main.update_portal`.
  The whole game loop moves into `portal`: `portal.update(opts)` (= the old
  `update_portal` body), `portal.apply(result, opts)`, `portal.restore_image(opts)`,
  `portal.remove_chain(...)`. `portal` is the only module that references any
  `wl_*` global. `main` requires `projection`, `parallelogram`, `frame_solver`
  only; it never requires `portal`.
  - `main.lua`: delete `run_in_game`, `run_in_game_unprotected`, `apply`,
    `discover_points`, `plane_state`? `plane_state` is pure geometry over
    points + camera position — keep it in `main` (no `wl_*`), call it from
    `portal.update`.
  - `portal.update(opts)` reads camera + points (via `wl_*`), calls
    `main.solve`, `portal.apply`, sets visibility, fires the callbacks.
  - In-game call becomes `WF.portal.update{ layer = ..., prefix = ... }`.
  - The § "All run_in_game options" table in `DOCUMENTATION.md` moves under
    `portal.update`; `prev_camera` example calls `WF.portal.read_camera()`.
- **`run_in_game` deprecation:** **no alias** (decision). Update the game prop
  code at the same time as the bundle is re-executed.
- **Comment cleanup:** the "only module that calls `wl_*`" comment in
  `vector.lua` ("vector.lua may use the wl_vector_* math functions") becomes
  false after B — update it.
- **Docs:** add a `DOCUMENTATION.md` § 3 note that `portal.update` runs every
  frame (the existing log-flood warning already covers this; reword the name).
- **Tests:** after B and C, re-run the suite and update the count in
  `README.md` / `docs/test_results.txt`.

---

## E. Execution order (for the implementer, not done here)

1. Rename module + move the loop: `unreal_adapter.lua` → `portal.lua`, add
   `portal.update` / `portal.apply`, delete `main.run_in_game`,
   `run_in_game_unprotected`, `main.apply`, `discover_points` from `main`.
2. Remove vector reassignment (`src/vector.lua`).
3. Fix `tools/build_bundle.lua`; rebuild `dist/game_bundle.lua`.
4. Fix `tests/cases.lua` (engine-input float32 mock), `tests/test_all.lua`,
   `tests/sandbox_check.lua`.
5. Fix `DOCUMENTATION.md`, `DEVELOPER.md`, `README.md`; add a `TASKS_DONE.md`
   entry.
6. Run `lua tests/test_all.lua`, `lua tools/build_bundle.lua && lua
   tests/sandbox_check.lua && lua tools/make_examples.lua`; record results.
7. Update the game prop code (rename `WF.main.run_in_game` → `WF.portal.update`).

---

## F. Risks

- **In-game scripts** that call `WF.main.run_in_game` by name break on rename;
  with no alias, the game prop code must be updated in the same step as the
  bundle rebuild (E step 7).
- **Float32 coverage** moves from the vector-arith mock to the engine-input mock
  (§ B): the engine handing us float32 positions/camera/scale is the real path,
  and the new mock exercises it. The recorded vector-backend result (worst
  5.5e-5 px) stays in `docs/test_results.txt` as history.
- **Public surface changes:** `main` no longer exposes `apply` / `run_in_game`;
  everything game-facing is under `WF.portal`. Any saved scripts, notes, and
  docs that name `WF.main.*` game functions must be updated.
