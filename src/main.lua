-- main.lua : the geometry of the portal, with no knowledge of the game.
--
--   main.solve(input)            pure geometry, returns frame parameters (never touches the UI)
--   main.reconstruct(result)     intersection of the solved frames (engine emulation)
--   main.restore_image(parent_params, opts)
--                            the inverse of an existing chain of box options
--   main.validate_result(result) finiteness check of everything that would be written
--   main.plane_state(points, cam_pos, prev_pos)
--                            camera position vs the portal plane (pure geometry)
--   main.cross_test(points, camera, prev_pos, projection, viewport)
--                            does the camera pass THROUGH the portal, not merely through
--                            its plane (see PLAN_CROSSING.md section B)
--
-- The game loop is not here: src/portal.lua reads the camera and the points,
-- calls main.solve and writes the UI (portal.update / portal.apply).
-- No wl_* function name appears in this file, and it never requires portal.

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
main.FLOAT_EPS = 1e-7      -- floor for that dead zone: the single-precision resolution of the
                         -- camera coordinate the engine handed us
main.COVER_BACK = 0.25     -- fraction of the portal size the coverage sample sits BEFORE the plane

-- Camera position vs the plane of the portal. No state is kept: the caller
-- passes the previous camera position (prev_pos, may be nil).
--   distance       signed distance camera -> plane (sign is arbitrary but the same
--                  for prev and now, so only a change of sign means something)
--   eps            max(PLANE_EPS * portal size, FLOAT_EPS * |camera coordinate|). The second
--                  term is not decoration: the engine hands us the camera position in
--                  single precision, so a position near 1e5 cm cannot be resolved finer
--                  than about 0.01 cm, and a camera standing still would flap sides forever.
--   on_plane       |distance| < eps: no definite side this frame
--   crossed        previous and current camera are on definite, opposite sides
--   step           |cam_pos - prev_pos| in cm; a player teleport shows up here (a segment
--                  that spans a teleport must not be read as a crossing)
--   hit / t        where the segment prev -> cam crosses the plane, and the parameter. Present
--                  whenever the SEGMENT crosses at all, so also inside the dead zone;
--                  dot(hit - centroid, normal) is 0 within 1e-9
--   front_to_back  true when the camera started on the side the normal points to. Which side
--                  is "front" is the caller's convention: the normal follows the point order.
--   normal         the unit plane normal, as projection.validate_points gives it
--   portal_size    the largest distance between two points, cm (the caller's step limit
--                  and portal.cross state are derived from it)
-- Params: points = portal points, cam_pos = current camera position,
--         prev_pos = camera position of the previous frame (nil on the first).
-- Returns { distance, eps, on_plane, crossed, prev_distance?, step, hit, t, normal,
--          front_to_back, portal_size }; returns nil if the points or the camera cannot
--          give a plane.
local function plane_core(points, cp, pp)
  local ordered, info = projection.validate_points(points)
  if not ordered then return nil end
  local n, c, size = info.normal, info.centroid, info.size
  local eps = main.PLANE_EPS * size
  local coord = math.max(math.abs(cp.x), math.abs(cp.y), math.abs(cp.z))
  if coord * main.FLOAT_EPS > eps then eps = coord * main.FLOAT_EPS end
  local d = vector.dot3(vector.sub3(cp, c), n)
  local st = { distance = d, eps = eps, on_plane = math.abs(d) < eps, crossed = false,
               normal = n, portal_size = size }
  if not pp then return st, ordered, info end
  local dp = vector.dot3(vector.sub3(pp, c), n)
  st.prev_distance = dp
  st.step = vector.len3(vector.sub3(cp, pp))
  st.crossed = (dp <= -eps and d >= eps) or (dp >= eps and d <= -eps)
  if (dp > 0) ~= (d > 0) and dp ~= d then
    local t = dp / (dp - d)
    st.t = t
    st.hit = vector.lerp3(pp, cp, t)
    st.front_to_back = dp > 0
  end
  return st, ordered, info
end

function main.plane_state(points, cam_pos, prev_pos)
  local cp = cam_pos and vector.to3(cam_pos)
  if not cp then return nil end
  local st = plane_core(points, cp, prev_pos and vector.to3(prev_pos))
  return st
end

-- Does the camera pass THROUGH the portal, or only through its plane? Pure geometry: no
-- wl_* call, no state kept (the caller passes the previous camera position). The plane
-- alone is not enough, because the plane is INFINITE - walking past the side of a portal
-- is a plane crossing. Three tests:
--   1 crossed     the segment changed side (from plane_core)
--   2 inside      the crossing point is inside the aperture (hit_margin > 0, in cm; the
--                 margin is reported, so a caller can also require that the PLAYER fits
--                 through, not just the point)
--   3 coverage    at a camera COVER_BACK * portal size BEFORE the crossing point, the
--                 projected aperture already covers the whole viewport (covers_viewport) and
--                 the screen centre (center_inside). The sample is placed before the plane and
--                 never on it: on the plane the projection is degenerate, and the crossing
--                 frame is usually an edge-on sliver. Sampling before the plane is what makes
--                 the pass seamless. The heuristic "top and bottom of the portal are about the
--                 height of the screen" is only a special case of this test, and it fails
--                 under camera roll, at grazing angles and for non-rectangular portals.
-- Params:
--   points         the portal points
--   camera         the CURRENT camera: { position, rotation } or { position, forward, up }.
--                  The position decides the crossing, the orientation decides the coverage.
--   prev_position  camera position of the previous frame (nil: no crossing is possible)
--   projection_opts, viewport
--                  as main.solve
--   opts           { cover_back = main.COVER_BACK }
-- Returns the plane_state fields plus hit_margin, inside, coverage and verdict, where
-- verdict = crossed AND inside AND coverage.covers_viewport (the strict predicate). When the
-- sample camera sees no aperture at all (looking away, portal behind the camera) coverage is
-- absent and coverage_error carries the code. Returns nil when the points or the camera
-- give no plane.
function main.cross_test(points, camera, prev_position, projection_opts, viewport, opts)
  opts = opts or {}
  local cp = camera and vector.to3(camera.position)
  if not cp then return nil end
  local pp = prev_position and vector.to3(prev_position)
  local st, ordered, info = plane_core(points, cp, pp)
  if not st then return nil end
  if st.hit then
    -- 2. the crossing point against the aperture, in the portal's own plane. The basis is
    --    right-handed about the normal (u x v = normal) - the same construction
    --    projection.cyclic_order sorts the points with - so the 2D polygon has the positive
    --    orientation that polygon.halfplanes expects.
    local u = vector.norm3(vector.sub3(ordered[2], ordered[1]))
    if u then
      local v = vector.cross3(info.normal, u)
      local poly2 = {}
      for i = 1, #ordered do
        local dd = vector.sub3(ordered[i], info.centroid)
        poly2[i] = { x = vector.dot3(dd, u), y = vector.dot3(dd, v) }
      end
      local dh = vector.sub3(st.hit, info.centroid)
      local hp = { x = vector.dot3(dh, u), y = vector.dot3(dh, v) }
      st.hit_margin = polygon.inside_distance(poly2, hp)
      st.inside = st.hit_margin > 0
    end
    -- 3. coverage at a camera before the crossing point, with the CURRENT orientation.
    if pp then
      local dir = vector.norm3(vector.sub3(cp, pp))
      if dir then
        local near = (projection_opts and projection_opts.near) or projection.DEFAULT_NEAR
        local back = math.max((opts.cover_back or main.COVER_BACK) * info.size, 2 * near, st.eps)
        local sample = { position = vector.add3(st.hit, vector.scale3(dir, -back)) }
        if camera.rotation then sample.rotation = camera.rotation end
        if camera.forward then sample.forward, sample.up = camera.forward, camera.up end
        local proj, e = projection.project_polygon(points, sample, projection_opts, viewport)
        if proj then
          local full = viewport.width * viewport.height
          local area = polygon.area(proj.polygon)
          st.coverage = {
            -- the polygon is already clipped to the viewport, so equal area = full cover
            covers_viewport = area >= full * (1 - main.FULLSCREEN_TOL),
            center_inside = polygon.contains(proj.polygon,
              { x = 0.5 * viewport.width, y = 0.5 * viewport.height }, 0),
            area = area, area_ratio = area / full,
            behind_camera = proj.behind_camera,
            sample_back = back, sample_position = sample.position,
          }
        else
          st.coverage_error = e and e.code or "unknown"
        end
      end
    end
  end
  st.verdict = false
  if st.crossed and st.inside and st.coverage and st.coverage.covers_viewport then
    st.verdict = true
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

  local viewport_area, cover_area = vp.width * vp.height, polygon.area(poly)
  local result = {
    status = "ok",
    -- the polygon is already clipped to the viewport, so equal area = full cover
    fills_screen = cover_area >= viewport_area * (1 - main.FULLSCREEN_TOL),
    -- the same measurement as a NUMBER: a latch that ENTERS at one threshold and EXITS
    -- at another needs the ratio, not the boolean (PLAN_CROSSING.md section H-1)
    cover_area = cover_area,
    cover_ratio = cover_area / viewport_area,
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

return main
