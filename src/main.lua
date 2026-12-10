-- main.lua : the full algorithm.
--
--   main.solve(input)            pure geometry, returns frame parameters (never touches the UI)
--   main.reconstruct(result)     intersection of the solved frames (engine emulation)
--   main.apply(result, adapter)  writes a validated result to the UI through unreal_adapter
--   main.run_in_game(opts)       reads camera + points from the game, solves, applies

local vector = require("vector")
local matrix = require("matrix")
local polygon = require("polygon")
local polygon_clip = require("polygon_clip")
local projection = require("projection")
local parallelogram = require("parallelogram")
local frame_solver = require("frame_solver")

local main = {}

main.VERIFY_TOL = 1e-3 -- px, frame intersection vs reference polygon
main.FULLSCREEN_TOL = 1e-6 -- relative area, rounding allowance for "fills the screen"
main.PLANE_EPS = 1e-3      -- dead zone around the portal plane, relative to the portal size

-- Camera position vs the plane of the portal. No state is kept: the caller
-- passes the previous camera position (prev_pos, may be nil).
--   distance       signed distance camera -> plane (sign is arbitrary but the same
--                  for prev and now, so only a change of sign means something)
--   on_plane       |distance| < eps: no definite side this frame
--   crossed        previous and current camera are on definite, opposite sides
-- Params: points = portal points, cam_pos = current camera position,
--         prev_pos = camera position of the previous frame (nil on the first).
-- Returns { distance, eps, on_plane, crossed, prev_distance? };
-- returns nil if the points or the camera cannot give a plane.
function main.plane_state(points, cam_pos, prev_pos)
  local cp = cam_pos and vector.to3(cam_pos)
  if not cp then return nil end
  local ordered, info = projection.validate_points(points)
  if not ordered then return nil end
  local n, c = info.normal, info.centroid
  local eps = main.PLANE_EPS * info.size
  local d = vector.dot3(vector.sub3(cp, c), n)
  local st = { distance = d, eps = eps, on_plane = math.abs(d) < eps, crossed = false }
  local pp = prev_pos and vector.to3(prev_pos)
  if pp then
    local dp = vector.dot3(vector.sub3(pp, c), n)
    st.prev_distance = dp
    st.crossed = (dp <= -eps and d >= eps) or (dp >= eps and d <= -eps)
  end
  return st
end

local function fail(stage, e)
  return { status = "error", stage = stage, code = e and e.code or "unknown", message = e and e.message or "",
           behind_camera = e and e.behind_camera }
end

local function viewport_rect(vw, vh)
  return { { x = 0, y = 0 }, { x = vw, y = 0 }, { x = vw, y = vh }, { x = 0, y = vh } }
end

-- Region that the engine would show: viewport rect clipped by every frame.
-- Params: result = a main.solve result (status ok).
-- Returns region (clipped screen polygon), abs_list (absolute transform of each frame).
function main.reconstruct(result)
  local model = result.model
  local region = viewport_rect(model.width, model.height)
  local params = {}
  for i = 1, #result.frames do params[i] = result.frames[i].params end
  local abs_list = frame_solver.chain_absolute(params, model)
  for i = 1, #abs_list do
    local corners = frame_solver.rect_corners(abs_list[i], model.base)
    region = polygon_clip.clip_halfplanes(region, polygon.halfplanes(corners))
  end
  return region, abs_list
end

-- input = {
--   points     = { p1, p2, ..., pN }  N >= 3 coplanar points of a convex polygon,
--                world positions ({x,y,z} or {1,2,3}), any order
--   camera     = { position = ..., rotation = {pitch, yaw, roll} } or forward/up
--   projection = { type = "perspective", fov_deg = 90, fov_y_deg = nil, near = 0.01, far = nil }
--                | { type = "orthographic", width = ..., near = 0, far = nil }
--   viewport   = { width = 1920, height = 1080 }
--   options    = { margin = 4, pairing = "best"|"adjacent", skip_border_edges = true,
--                  model = { mode = "auto", pivot = {x,y}, base = {...}, root = affine, ... } }
-- }
-- Returns { status = "ok", polygon, vertex_count, frame_count, frames = { {index, params,
-- corners, edges, absolute, local_transform} }, image, model, fills_screen,
-- diagnostics, verification },
--      or { status = "error", stage, code, message }  (see DOCUMENTATION.md, error codes).
function main.solve(input)
  if type(input) ~= "table" then return fail("input", { code = "invalid_input", message = "input must be a table" }) end
  local opts = input.options or {}
  local vp = input.viewport

  -- 1. projection with homogeneous clipping
  local proj, e = projection.project_polygon(input.points, input.camera, input.projection, vp)
  if not proj then return fail("projection", e) end
  local poly = proj.polygon

  -- 2. parallelogram decomposition
  local skip = opts.skip_border_edges
  if skip == nil then skip = true end
  local pars, info = parallelogram.decompose(poly, {
    margin = opts.margin, pairing = opts.pairing,
    skip_border = skip and { width = vp.width, height = vp.height } or nil,
  })
  if not pars then return fail("decomposition", info) end

  -- 3. relative frame transforms
  local mopts = opts.model or {}
  local model = frame_solver.make_model({
    width = vp.width, height = vp.height, base = mopts.base, image_base = mopts.image_base,
    image_rect = mopts.image_rect,
    pivot = mopts.pivot, root = mopts.root, mode = mopts.mode, max_shear_deg = mopts.max_shear_deg,
    scale_min = mopts.scale_min, scale_max = mopts.scale_max,
  })
  local sol, se = frame_solver.solve(pars, model)
  if not sol then return fail("frame_solver", se) end

  local frames = {}
  for i = 1, #sol.frames do
    local f = sol.frames[i]
    frames[i] = { index = i, params = f.params, corners = pars[i].corners, edges = pars[i].edges,
                  absolute = f.absolute, local_transform = f.local_transform }
  end

  local result = {
    status = "ok",
    -- the polygon is already clipped to the viewport, so equal area = full cover
    fills_screen = polygon.area(poly) >= vp.width * vp.height * (1 - main.FULLSCREEN_TOL),
    polygon = poly,
    vertex_count = #poly,
    frame_count = #frames,
    frames = frames,
    image = sol.image,
    model = model,
    diagnostics = {
      behind_camera = proj.behind_camera,
      active_planes = proj.active_planes,
      clipped_vertex_count = proj.clipped_vertex_count,
      strips = #info.strips,
      input_order = proj.input.order,
      is_rectangle = proj.input.is_rectangle,
      point_count = proj.input.count,
      max_corner_error = sol.max_corner_error,
    },
  }

  -- 4. self-check: intersection of the decoded frames == reference polygon
  local region = main.reconstruct(result)
  local rpoly = polygon.normalize(region)
  if not rpoly then
    return fail("verification", { code = "verification_failed", message = "frame intersection is empty" })
  end
  local d = polygon.mutual_distance(poly, rpoly)
  local area_ref, area_rec = polygon.area(poly), polygon.area(rpoly)
  result.verification = { max_vertex_distance = d, area_reference = area_ref, area_reconstructed = area_rec }
  if d > main.VERIFY_TOL then
    return fail("verification", { code = "verification_failed",
      message = string.format("frame intersection differs from the polygon by %.4g px", d) })
  end
  return result
end

-- Content image for an existing chain of boxes: reverts every parent transform.
-- parent_params = list of option tables, outermost box first (7 values each).
-- opts = { width, height, image_rect, pivot, base, image_base, root, mode, ... }
-- Returns { status = "ok", image = {params, corner_error, width, height}, model }
--      or { status = "error", stage, code, message }.
function main.restore_image(parent_params, opts)
  local m = frame_solver.make_model(opts)
  local img, e = frame_solver.restore_image(parent_params, m)
  if not img then return fail("restore_image", e) end
  return { status = "ok", image = img, model = m }
end

-- Checks that every value that would be written is finite.
-- Params: result = a main.solve result. Returns true, or false + the reason.
function main.validate_result(result)
  if type(result) ~= "table" or result.status ~= "ok" then return false, "result is not ok" end
  local names = frame_solver.PARAM_NAMES
  local function check(p, what)
    for i = 1, #names do
      if not vector.is_finite(p[names[i]]) then return false, what .. "." .. names[i] .. " is not finite" end
    end
    return true
  end
  for i = 1, #result.frames do
    local ok, m = check(result.frames[i].params, "frame " .. i)
    if not ok then return false, m end
  end
  return check(result.image.params, "image")
end

-- Writes the result through the adapter. Nothing is written if validation fails.
-- Params: result = main.solve result; adapter = unreal_adapter; opts = apply options
--   (layer, prefix, color, image_options, verify).
-- Returns true, chain  |  false, { code, message }.
function main.apply(result, adapter, opts)
  local ok, m = main.validate_result(result)
  if not ok then return false, { code = "invalid_result", message = m } end
  return adapter.apply_chain(result, opts)
end

-- Point objects for run_in_game: explicit names, or point_001, point_002, ...
-- for as long as they exist (so 3, 5, 6 ... points work without listing them).
local function discover_points(adapter, opts)
  if opts.point_names then return opts.point_names end
  local prefix = opts.point_prefix or "point_"
  local names = {}
  for k = 1, projection.MAX_POINTS do
    local name = prefix .. string.format("%03d", k)
    if not adapter.find_point(name, opts) then break end
    names[k] = name
  end
  return names
end

-- In-game convenience.
-- opts = {
--   layer        = "Portal UI Layer",  UI layer of THIS portal; found or spawned (UILayer)
--   prefix       = "PRJ_",             box / render target names, searched only below the layer
--   point_names  = {...}               or automatic point_001, point_002, ... (N >= 3)
--   point_prefix = "point_",           for the automatic search
--   points_parent = "My Portal",       optional: search the points only below this object
--   projection   = { type = "perspective", fov_deg = 90, near = 0.01 },
--   options      = {...}, color, image_options, verify,
--   keep_visible_behind = false,       true: do not hide the portal when all points are
--                                      behind the view (it keeps its last written shape)
--   prev_camera = {x,y,z},             camera position of an earlier frame, kept by the caller
--                                      (nil on the first frame); enables on_plane_cross
--   on_plane_cross = function(info),   called when the camera crossed the portal plane
--                                      between prev_camera and now (see main.plane_state);
--                                      called before projection, so it also works in
--                                      frames where the portal is a degenerate sliver
--   on_behind = function(result),      called on every run in which all points are behind
--                                      the view (also when keep_visible_behind is true)
--   on_fullscreen = function(result),  called on every run in which the portal image
--                                      covers the whole screen, after it was written
-- }
-- Returns the main.solve result with added point_names (and plane fields),
--   plus hidden/behind when the chain was hidden; on error the failing result
--   with point_names kept. A game-function error is returned as code
--   "engine_error" with the original message (run_in_game protects the caller).
function main.run_in_game(opts)
  -- game functions raise Lua errors (for example a missing object option);
  -- they come back as code "engine_error" instead of stopping the caller
  local ok, r = pcall(main.run_in_game_unprotected, opts)
  if ok then return r end
  return fail("engine", { code = "engine_error", message = tostring(r) })
end

function main.run_in_game_unprotected(opts)
  local adapter = require("unreal_adapter")
  opts = opts or {}
  local names = discover_points(adapter, opts)
  if #names < 3 then
    return fail("input", { code = "invalid_points",
      message = "at least 3 point objects are required, found " .. #names ..
        " (" .. (opts.point_prefix or "point_") .. "001 ...)" })
  end
  local points, pe = adapter.read_points(names, opts)
  if not points then return fail("input", pe) end
  local viewport = adapter.read_viewport()
  -- copy: the caller's options table is reused between runs, so values derived
  -- from the current resolution must not be stored in it
  local options = {}
  for k, v in pairs(opts.options or {}) do options[k] = v end
  options.model = adapter.ui_model(options.model, viewport)
  local camera = adapter.read_camera()
  local plane = main.plane_state(points, camera and camera.position, opts.prev_camera)
  if plane and plane.crossed and opts.on_plane_cross then
    opts.on_plane_cross(plane)
  end
  local input = {
    points = points,
    camera = camera,
    projection = opts.projection or { type = "perspective", fov_deg = 90, near = projection.DEFAULT_NEAR },
    viewport = viewport,
    options = options,
  }
  local result = main.solve(input)
  result.point_names = names
  if plane then
    result.plane_distance = plane.distance
    result.camera_on_plane = plane.on_plane
    result.crossed_plane = plane.crossed
  end
  if result.status ~= "ok" then
    -- all points behind the view: hide the chain instead of leaving a stale picture
    if result.code == "not_visible" and result.behind_camera == #points then
      result.behind = true
      if not opts.keep_visible_behind then
        result.hidden = adapter.set_chain_visible(opts.prefix or "PRJ_", false, opts)
      end
      if opts.on_behind then opts.on_behind(result) end
    end
    return result
  end
  local ok, ae = main.apply(result, adapter, opts)
  if not ok then
    local f = fail("apply", ae)
    f.point_names = names
    if plane then f.plane_distance, f.camera_on_plane, f.crossed_plane = plane.distance, plane.on_plane, plane.crossed end
    return f
  end
  if result.fills_screen and opts.on_fullscreen then opts.on_fullscreen(result) end
  return result
end

return main
