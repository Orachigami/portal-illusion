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

- [ ] I executed the code you suggested in the last task report. The result is task.png. Important info: any global lua context is shared among all scripts
