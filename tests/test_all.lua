-- Automated tests. Run from the project root:
--   lua tests/test_all.lua            (Lua 5.3)   or   luajit tests/test_all.lua
-- Optional: SEEDS=<n> environment variable for more random configurations.

package.path = "src/?.lua;tests/?.lua;" .. package.path

local vector = require("vector")
local matrix = require("matrix")
local polygon = require("polygon")
local polygon_clip = require("polygon_clip")
local projection = require("projection")
local parallelogram = require("parallelogram")
local frame_solver = require("frame_solver")
local main = require("main")
local portal = require("portal")
local cases = require("cases")

local abs = math.abs
local VW, VH = 1920, 1080
local CORNER_TOL = 0.5   -- px (agreed tolerance for frame corners)
local EDGE_TOL = 2.0     -- px (agreed tolerance for rendered edges)

-- ------------------------------------------------------------ mini framework
local passed, failed, current = 0, 0, ""
local failures = {}
local function check(cond, msg)
  if cond then passed = passed + 1
  else
    failed = failed + 1
    failures[#failures + 1] = current .. ": " .. tostring(msg)
  end
end
local function near(a, b, tol, msg)
  check(abs(a - b) <= tol, string.format("%s (got %.9g, want %.9g, tol %.3g)", msg or "near", a, b, tol))
end
local function test(name, fn)
  current = name
  local ok, e = pcall(fn)
  if not ok then failed = failed + 1; failures[#failures + 1] = name .. ": ERROR " .. tostring(e) end
end

local rng = cases.rng

local function solve_case(c, extra)
  local opts = c.options or {}
  if extra then for k, v in pairs(extra) do opts[k] = v end end
  return main.solve({ points = c.points, camera = c.camera, projection = c.projection,
                      viewport = { width = VW, height = VH }, options = opts })
end

-- pixel-sampling comparison of the reference polygon against the engine
-- emulation of the solved chain (missing = in polygon, not shown; extra = shown, not in polygon)
local function raster_compare(result, step)
  step = step or 8
  local poly = result.polygon
  local params = {}
  for i = 1, #result.frames do params[i] = result.frames[i].params end
  local abs_list = frame_solver.chain_absolute(params, result.model)
  local frame_hs = {}
  for i = 1, #abs_list do
    frame_hs[i] = polygon.halfplanes(frame_solver.rect_corners(abs_list[i], result.model.base))
  end
  local ref_hs = polygon.halfplanes(poly)
  local missing, extra, samples = 0, 0, 0
  local function dmin(hs, x, y)
    local m = math.huge
    for k = 1, #hs do
      local h = hs[k]
      local d = h.nx * x + h.ny * y + h.c
      if d < m then m = d end
    end
    return m
  end
  local y = step / 2
  while y < VH do
    local x = step / 2
    while x < VW do
      samples = samples + 1
      local dref = dmin(ref_hs, x, y)
      local shown = true
      for i = 1, #frame_hs do
        if dmin(frame_hs[i], x, y) < 0 then shown = false; break end
      end
      local band = abs(dref) <= 1e-6
      if not band then
        if dref > 0 and not shown then missing = missing + 1 end
        if dref < 0 and shown then extra = extra + 1 end
      end
      x = x + step
    end
    y = y + step
  end
  return missing, extra, samples
end

-- ======================================================== 10.1 projection

test("projection: point matches pinhole formula", function()
  local cam = { position = { x = 0, y = 0, z = 0 }, rotation = { pitch = 0, yaw = 0, roll = 0 } }
  local pr = { type = "perspective", fov_deg = 90, near = 1 }
  local p = projection.project_point({ x = 100, y = 50, z = 25 }, cam, pr, { width = VW, height = VH })
  -- view: x(right)=50, y(up)=25, depth=100; kx=1, ky=16/9
  near(p.x, (50 / 100 + 1) / 2 * VW, 1e-9, "sx")
  near(p.y, (1 - 25 * (16 / 9) / 100) / 2 * VH, 1e-9, "sy")
  local q = projection.project_point({ x = 100, y = 0, z = 0 }, cam, pr, { width = VW, height = VH })
  near(q.x, 960, 1e-9, "center x"); near(q.y, 540, 1e-9, "center y")
end)

test("projection: camera rotation (yaw 90 looks along +Y, pitch up)", function()
  local b = projection.camera_basis({ position = { x = 0, y = 0, z = 0 }, rotation = { pitch = 0, yaw = 90, roll = 0 } })
  near(b.f.y, 1, 1e-12, "forward y"); near(b.r.x, -1, 1e-12, "right = -X")
  local b2 = projection.camera_basis({ position = { x = 0, y = 0, z = 0 }, rotation = { pitch = 30, yaw = 0, roll = 0 } })
  near(b2.f.z, 0.5, 1e-12, "pitch up"); near(b2.u.x, -0.5, 1e-12, "up tilts back")
  local b3 = projection.camera_basis({ position = { x = 0, y = 0, z = 0 }, forward = { x = 1, y = 0, z = 0 } })
  near(b3.r.y, 1, 1e-12, "forward/up basis right"); near(b3.u.z, 1, 1e-12, "forward/up basis up")
end)

test("projection: random configurations give finite in-viewport convex polygons", function()
  local r = rng(12345)
  local n = tonumber(os.getenv and os.getenv("SEEDS") or nil) or 300
  local ok_count, counts = 0, {}
  for i = 1, n do
    local c = cases.random_case(r)
    local res = projection.project_rect(c.points, c.camera, c.projection, { width = VW, height = VH })
    if res then
      ok_count = ok_count + 1
      local poly = res.polygon
      counts[#poly] = (counts[#poly] or 0) + 1
      check(polygon.is_finite(poly), "finite #" .. i)
      check(polygon.is_convex(poly), "convex #" .. i)
      for k = 1, #poly do
        local p = poly[k]
        check(p.x >= 0 and p.x <= VW and p.y >= 0 and p.y <= VH,
          string.format("inside viewport #%d (%.6f, %.6f)", i, p.x, p.y))
      end
    end
  end
  check(ok_count > n * 0.5, "most random cases visible: " .. ok_count .. "/" .. n)
  local seen = 0
  for k, _ in pairs(counts) do seen = seen + 1 end
  check(seen >= 4, "several distinct vertex counts seen: " .. seen)
end)

test("projection: viewport clipping creates exact edge intersections", function()
  -- rectangle in the plane x = 100 (depth), spanning beyond the left screen edge
  local cam = { position = { x = 0, y = 0, z = 0 }, rotation = { pitch = 0, yaw = 0, roll = 0 } }
  local pr = { type = "perspective", fov_deg = 90, near = 1 }
  local pts = { { x = 100, y = -150, z = 20 }, { x = 100, y = 30, z = 20 }, { x = 100, y = 30, z = -20 }, { x = 100, y = -150, z = -20 } }
  local res = projection.project_rect(pts, cam, pr, { width = VW, height = VH })
  check(res ~= nil, "visible")
  local poly = res.polygon
  check(#poly == 4, "4 vertices after the left cut, got " .. #poly)
  local on_left = 0
  for i = 1, #poly do if poly[i].x == 0 then on_left = on_left + 1 end end
  check(on_left == 2, "two vertices exactly on x = 0")
  -- the cut vertices are on the projected rectangle edges y = const
  local yt = (1 - 20 * (16 / 9) / 100) / 2 * VH
  local yb = (1 + 20 * (16 / 9) / 100) / 2 * VH
  for i = 1, #poly do
    if poly[i].x == 0 then
      check(abs(poly[i].y - yt) < 1e-6 or abs(poly[i].y - yb) < 1e-6, "cut vertex on the edge line")
    end
  end
end)

test("projection: vertex counts 3..8 are produced", function()
  local wanted = { 3, 4, 5, 6, 7, 8 }
  local all = cases.count_cases()
  for _, n in ipairs(wanted) do
    local c = all[n]
    check(c ~= nil, "case for " .. n .. " exists")
    if c then
      local res, e = projection.project_rect(c.points, c.camera, c.projection, { width = VW, height = VH })
      check(res ~= nil, "visible for " .. n .. (e and (": " .. e.message) or ""))
      if res then check(#res.polygon == n, "want " .. n .. " vertices, got " .. #res.polygon) end
    end
  end
end)

test("projection: near plane clipping without unstable division", function()
  local c = cases.near_plane_case()
  local res, e = projection.project_rect(c.points, c.camera, c.projection, { width = VW, height = VH })
  check(res ~= nil, "visible " .. (e and e.message or ""))
  check(res.behind_camera >= 1, "at least one point behind the camera")
  local has_near = false
  for i = 1, #res.active_planes do if res.active_planes[i] == "near" then has_near = true end end
  check(has_near, "near plane active")
  check(polygon.is_finite(res.polygon) and polygon.is_convex(res.polygon), "finite convex")
  -- points extremely close to the near plane on both sides
  for _, eps in ipairs({ 1e-9, 1e-6, 1e-3 }) do
    local cam = { position = { x = 0, y = 0, z = 0 }, rotation = { pitch = 0, yaw = 0, roll = 0 } }
    local pr = { type = "perspective", fov_deg = 90, near = 10 }
    local pts = { { x = 10 - eps, y = -5, z = -5 }, { x = 10 - eps, y = 5, z = -5 }, { x = 200, y = 5, z = 5 }, { x = 200, y = -5, z = 5 } }
    local rr = projection.project_rect(pts, cam, pr, { width = VW, height = VH })
    check(rr ~= nil and polygon.is_finite(rr.polygon), "finite at eps " .. eps)
  end
end)

test("projection: orthographic keeps parallel edges parallel", function()
  local cam = { position = { x = 0, y = 0, z = 0 }, rotation = { pitch = 10, yaw = 20, roll = 5 } }
  local pr = { type = "orthographic", width = 400 }
  local pts = { { x = 200, y = -50, z = -30 }, { x = 230, y = 60, z = -20 }, { x = 220, y = 70, z = 40 }, { x = 190, y = -40, z = 30 } }
  local res = projection.project_rect(pts, cam, pr, { width = VW, height = VH })
  check(res ~= nil and #res.polygon == 4, "4 vertices")
  local p = res.polygon
  local e1, e3 = vector.sub2(p[2], p[1]), vector.sub2(p[3], p[4])
  near(vector.cross2(e1, e3) / (vector.len2(e1) * vector.len2(e3)), 0, 1e-9, "opposite edges parallel")
  -- explicit mapping check
  local q = projection.project_point({ x = 50, y = 100, z = 0 }, { position = { x = 0, y = 0, z = 0 }, rotation = { pitch = 0, yaw = 0, roll = 0 } }, pr, { width = VW, height = VH })
  near(q.x, (100 / 200 + 1) / 2 * VW, 1e-9, "ortho x")
end)

test("projection: far plane clipping", function()
  local cam = { position = { x = 0, y = 0, z = 0 }, rotation = { pitch = 0, yaw = 0, roll = 0 } }
  local pr = { type = "perspective", fov_deg = 90, near = 1, far = 500 }
  local pts = { { x = 100, y = -10, z = -10 }, { x = 100, y = 10, z = -10 }, { x = 1000, y = 10, z = -10 }, { x = 1000, y = -10, z = -10 } }
  local res = projection.project_rect(pts, cam, pr, { width = VW, height = VH })
  check(res ~= nil, "visible")
  local has_far = false
  for i = 1, #res.active_planes do if res.active_planes[i] == "far" then has_far = true end end
  check(has_far, "far plane active")
  -- far edge projects to depth 500: x = 960 +- 10/500*960
  local xs = {}
  for i = 1, #res.polygon do xs[#xs + 1] = res.polygon[i].x end
  table.sort(xs)
  near(xs[1], 960 - 10 / 100 * 960, 1e-6, "near-left x")
end)

test("projection: bow-tie input order is repaired", function()
  local cam = { position = { x = 0, y = 0, z = 0 }, rotation = { pitch = 0, yaw = 0, roll = 0 } }
  local pr = { type = "perspective", fov_deg = 90, near = 1 }
  local pts = { { x = 100, y = -10, z = 10 }, { x = 100, y = 10, z = 10 }, { x = 100, y = -10, z = -10 }, { x = 100, y = 10, z = -10 } }
  local res = projection.project_rect(pts, cam, pr, { width = VW, height = VH })
  check(res ~= nil and #res.polygon == 4 and polygon.is_convex(res.polygon), "convex quad")
  near(polygon.area(res.polygon), (0.2 * 960) * (0.2 * (16 / 9) * 540) * 4 / 4 * 1, 1e-6, "area")
end)

-- ======================================================== error handling (9)

test("errors: invalid input is reported, never NaN", function()
  local cam = { position = { x = 0, y = 0, z = 0 }, rotation = { pitch = 0, yaw = 0, roll = 0 } }
  local pr = { type = "perspective", fov_deg = 90, near = 1 }
  local good = { { x = 100, y = -10, z = 10 }, { x = 100, y = 10, z = 10 }, { x = 100, y = 10, z = -10 }, { x = 100, y = -10, z = -10 } }
  local function code(points, camera, proj, vp)
    local r = main.solve({ points = points, camera = camera, projection = proj, viewport = vp or { width = VW, height = VH } })
    return r.status == "error" and r.code or "ok"
  end
  local nanp = { { x = 0 / 0, y = 0, z = 0 }, good[2], good[3], good[4] }
  check(code(nanp, cam, pr) == "invalid_points", "NaN point")
  check(code({ good[1], good[2] }, cam, pr) == "invalid_points", "2 points")
  check(code({ good[1], good[2], good[3] }, cam, pr) == "ok", "3 points are a valid polygon")
  check(code({ good[1], good[2], good[3], good[4], { x = 100, y = 0, z = 2 } }, cam, pr) == "invalid_points", "point inside: not convex")
  check(code({ good[1], good[1], good[3], good[4] }, cam, pr) == "invalid_points", "duplicate point")
  check(code({ good[1], good[2], good[3], { x = 150, y = -10, z = -10 } }, cam, pr) == "invalid_points", "non-planar")
  check(code(good, cam, { type = "perspective", fov_deg = 0 }) == "invalid_camera", "fov 0")
  check(code(good, cam, { type = "perspective", fov_deg = 90, near = -1 }) == "invalid_camera", "near < 0")
  check(code(good, cam, { type = "perspective", fov_deg = 90, near = 5, far = 2 }) == "invalid_camera", "far < near")
  check(code(good, cam, { type = "fisheye" }) == "invalid_camera", "unknown type")
  check(code(good, { position = { x = 0, y = 0, z = 0 } }, pr) == "invalid_camera", "no orientation")
  check(code(good, { position = { x = 0, y = 0, z = 0 }, forward = { x = 0, y = 0, z = 1 } }, pr) == "invalid_camera", "up parallel forward")
  check(code(good, cam, pr, { width = 0, height = 10 }) == "invalid_viewport", "zero viewport")
  -- all points behind the camera
  local behind = { { x = -100, y = -10, z = 10 }, { x = -100, y = 10, z = 10 }, { x = -100, y = 10, z = -10 }, { x = -100, y = -10, z = -10 } }
  check(code(behind, cam, pr) == "not_visible", "behind camera")
  -- edge-on rectangle (plane contains the camera)
  local edge_on = { { x = 100, y = -10, z = 0 }, { x = 100, y = 10, z = 0 }, { x = 200, y = 10, z = 0 }, { x = 200, y = -10, z = 0 } }
  check(code(edge_on, cam, pr) == "degenerate_polygon", "edge-on -> degenerate")
  -- outside the frustum sideways
  local side = { { x = 100, y = 500, z = 10 }, { x = 100, y = 600, z = 10 }, { x = 100, y = 600, z = -10 }, { x = 100, y = 500, z = -10 } }
  check(code(side, cam, pr) == "not_visible", "outside frustum")
end)

test("errors: singular matrices and invalid scales", function()
  local inv, e = matrix.affine_inverse(matrix.affine(1, 2, 2, 4, 0, 0))
  check(inv == nil and e == "singular_matrix", "singular detected")
  local inv2, e2 = matrix.affine_inverse(matrix.affine(0 / 0, 0, 0, 1, 0, 0))
  check(inv2 == nil and e2 == "invalid_matrix", "NaN matrix detected")
  local model = frame_solver.make_model({ width = VW, height = VH })
  local p, pe = frame_solver.params_from_local(matrix.affine(1, 0, 0, -1, 0, 0), model)
  check(p == nil and pe.code == "mirrored_matrix", "mirror rejected")
  local p2, pe2 = frame_solver.params_from_local(matrix.affine(1e-7, 0, 0, 1e-7, 0, 0), model)
  check(p2 == nil and pe2.code == "invalid_scale", "tiny scale rejected")
  local sm = frame_solver.make_model({ width = VW, height = VH, mode = "shear", max_shear_deg = 30 })
  local p3, pe3 = frame_solver.params_from_local(matrix.affine(1, 5, 0, 1, 0, 0), sm)
  check(p3 == nil and pe3.code == "invalid_shear", "shear limit")
  local ok = main.validate_result({ status = "ok", frames = { { params = { XScale = 0 / 0 } } }, image = {} })
  check(not ok, "NaN result is not applied")
  local zero = polygon.normalize({ { x = 1, y = 1 }, { x = 1, y = 1 }, { x = 5, y = 5 } })
  check(zero == nil, "zero-length edges collapse to degenerate")
end)

-- ======================================================== 10.2 geometry

test("geometry: decomposition parallelograms contain the polygon, tight sides on edges", function()
  local r = rng(777)
  for i = 1, 200 do
    local poly = cases.random_convex(r, 3 + (i % 8))
    local pars = parallelogram.decompose(poly, { margin = 3 })
    check(pars ~= nil, "decompose #" .. i)
    if pars then
      local covered = {}
      for k = 1, #pars do
        check(polygon.max_outside(poly, pars[k].corners) <= 1e-7, "contains #" .. i)
        for _, e in ipairs(pars[k].edges) do covered[e] = true end
      end
      for e = 1, #poly do check(covered[e], "edge " .. e .. " covered #" .. i) end
      local ns = #parallelogram.strips(poly)
      check(#pars >= math.floor((ns + 1) / 2) and #pars <= ns, "ceil(strips/2) <= frames <= strips #" .. i)
      -- intersection == polygon
      local region = { { x = -1e5, y = -1e5 }, { x = 1e5, y = -1e5 }, { x = 1e5, y = 1e5 }, { x = -1e5, y = 1e5 } }
      for k = 1, #pars do region = polygon_clip.clip_halfplanes(region, parallelogram.halfplanes(pars[k])) end
      local rp = polygon.normalize(region)
      check(rp and polygon.mutual_distance(poly, rp) < 1e-6, "intersection equals polygon #" .. i)
    end
  end
end)

test("geometry: parallel opposite edges share one strip", function()
  local rect = { { x = 100, y = 100 }, { x = 500, y = 100 }, { x = 500, y = 300 }, { x = 100, y = 300 } }
  local strips = parallelogram.strips(rect)
  check(#strips == 2, "rectangle -> 2 strips, got " .. #strips)
  local pars = parallelogram.decompose(rect)
  check(#pars == 1, "rectangle -> 1 frame")
  local hexagon = {}
  for k = 0, 5 do hexagon[#hexagon + 1] = { x = 960 + 300 * math.cos(k * math.pi / 3), y = 540 + 300 * math.sin(k * math.pi / 3) } end
  check(#parallelogram.decompose(hexagon) == 2, "regular hexagon -> 3 strips -> 2 frames")
end)

test("geometry: viewport border edges need no frame", function()
  local poly = { { x = 0, y = 0 }, { x = 1920, y = 0 }, { x = 1920, y = 700 }, { x = 0, y = 900 } }
  local pars = parallelogram.decompose(poly, { skip_border = { width = VW, height = VH } })
  check(#pars == 1, "only the slanted edge needs a frame, got " .. #pars)
  local full = { { x = 0, y = 0 }, { x = 1920, y = 0 }, { x = 1920, y = 1080 }, { x = 0, y = 1080 } }
  check(#parallelogram.decompose(full, { skip_border = { width = VW, height = VH } }) == 0, "full screen -> 0 frames")
end)

test("geometry: nearly parallel edges get separate frames", function()
  -- thin trapezoid: top and bottom edges differ by 0.5 deg
  local poly = polygon.normalize({ { x = 100, y = 500 }, { x = 1800, y = 500 }, { x = 1800, y = 515 }, { x = 100, y = 530 } })
  local pars = parallelogram.decompose(poly)
  check(pars ~= nil, "decomposes")
  for k = 1, #pars do check(pars[k].sin >= parallelogram.PAIR_MIN_SIN, "no flat pair") end
end)

test("geometry: pairing modes", function()
  local oct = {}
  for k = 0, 7 do oct[#oct + 1] = { x = 960 + 400 * math.cos(k * math.pi / 4 + 0.1), y = 540 + 400 * math.sin(k * math.pi / 4 + 0.1) } end
  local best = parallelogram.decompose(oct, { pairing = "best" })
  local adj = parallelogram.decompose(oct, { pairing = "adjacent" })
  check(#best == 2 and #adj == 2, "octagon: 4 strips -> 2 frames")
  check(best[1].sin > 0.99 and best[2].sin > 0.99, "best pairing uses perpendicular strips")
  check(adj[1].sin < 0.75, "adjacent pairing uses 45-degree strips")
end)

-- ======================================================== 10.3 transformations

test("transform: compose/decompose round trip (all modes)", function()
  local r = rng(4242)
  for _, mode in ipairs({ "auto", "shear", "rotation", "optimal" }) do
    local model = frame_solver.make_model({ width = VW, height = VH, mode = mode })
    for i = 1, 300 do
      local th = r() * 2 * math.pi
      local s1, s2 = 0.05 + 3 * r(), 0.05 + 3 * r()
      local a = (r() - 0.5) * 2
      local c, s = math.cos(th), math.sin(th)
      local A = matrix.affine(c * s1, c * a * s2 - s * s2, s * s1, s * a * s2 + c * s2, (r() - 0.5) * 3000, (r() - 0.5) * 3000)
      local p = frame_solver.params_from_local(A, model)
      if p then
        local B = frame_solver.local_from_params(p, model)
        check(matrix.affine_max_diff(A, B) < 1e-6, mode .. " round trip #" .. i)
        if mode == "shear" then check(p.RotationOffset == 0, "shear mode uses no rotation") end
        if mode == "rotation" then check(p.YShear == 0, "rotation mode uses no YShear") end
      else
        check(mode == "shear", mode .. " must always decompose a positive matrix #" .. i)
      end
    end
  end
end)

test("transform: UMG order Scale -> Shear -> Rotation -> Translation about the pivot", function()
  local model = frame_solver.make_model({ width = 200, height = 100 })
  -- pure translation moves the rect
  local G = frame_solver.local_from_params({ XScale = 1, YScale = 1, XShear = 0, YShear = 0, RotationOffset = 0, XPositionOffset = 30, YPositionOffset = -10 }, model)
  near(G.tx, 30, 1e-12, "tx"); near(G.ty, -10, 1e-12, "ty")
  -- scale keeps the pivot (center) fixed
  local S = frame_solver.local_from_params({ XScale = 0.5, YScale = 2, XShear = 0, YShear = 0, RotationOffset = 0, XPositionOffset = 0, YPositionOffset = 0 }, model)
  local c = matrix.affine_apply(S, { x = 100, y = 50 })
  near(c.x, 100, 1e-12, "pivot x fixed"); near(c.y, 50, 1e-12, "pivot y fixed")
  -- XShear 45 deg: bottom edge shifts right by its height relative to the top (after scale)
  local H = frame_solver.local_from_params({ XScale = 1, YScale = 2, XShear = 45, YShear = 0, RotationOffset = 0, XPositionOffset = 0, YPositionOffset = 0 }, model)
  local tl, bl = matrix.affine_apply(H, { x = 0, y = 0 }), matrix.affine_apply(H, { x = 0, y = 100 })
  near(bl.x - tl.x, 200, 1e-9, "shear applied after scale: dx = tan45 * (YScale*h)")
  -- rotation 90: +x maps to +y (clockwise on screen)
  local R = frame_solver.local_from_params({ XScale = 1, YScale = 1, XShear = 0, YShear = 0, RotationOffset = 90, XPositionOffset = 0, YPositionOffset = 0 }, model)
  local d = matrix.affine_apply_linear(R, { x = 1, y = 0 })
  near(d.x, 0, 1e-12, "rot x"); near(d.y, 1, 1e-12, "rot y")
end)

test("transform: relative chain reproduces absolute targets; absolute-as-local fails", function()
  local r = rng(99)
  local worst, naive_worst = 0, 0
  for i = 1, 100 do
    local poly = cases.random_convex(r, 5 + (i % 6))
    local pars = parallelogram.decompose(poly, { margin = 4 })
    local model = frame_solver.make_model({ width = VW, height = VH })
    local sol, e = frame_solver.solve(pars, model)
    check(sol ~= nil, "solve #" .. i .. (e and (": " .. e.message) or ""))
    if sol then
      local params, naive = {}, {}
      for k = 1, #sol.frames do
        params[k] = sol.frames[k].params
        local root_inv = matrix.affine_identity()
        naive[k] = frame_solver.params_from_local(matrix.affine_mul(root_inv, sol.frames[k].target), model)
      end
      local chain = frame_solver.chain_absolute(params, model)
      for k = 1, #chain do
        local c1 = frame_solver.rect_corners(chain[k], model.base)
        for q = 1, 4 do
          local dd = vector.dist2(c1[q], pars[k].corners[q])
          if dd > worst then worst = dd end
        end
      end
      if #pars >= 2 and naive[2] then
        local nchain = frame_solver.chain_absolute(naive, model)
        local c2 = frame_solver.rect_corners(nchain[2], model.base)
        local dd = vector.dist2(c2[1], pars[2].corners[1])
        if dd > naive_worst then naive_worst = dd end
      end
      -- content layer renders as a plain full-viewport layer
      local all = {}
      for k = 1, #params do all[k] = params[k] end
      all[#all + 1] = sol.image.params
      local ic = frame_solver.chain_absolute(all, model)
      local corners = frame_solver.rect_corners(ic[#ic], model.image_base)
      near(corners[1].x, 0, 1e-4, "image TL x"); near(corners[3].y, VH, 1e-4, "image BR y")
    end
  end
  check(worst <= 1e-6, string.format("relative chain corner error %.3g px", worst))
  check(naive_worst > 1, string.format("absolute params applied as local are wrong (%.3g px)", naive_worst))
end)

test("transform: non-identity root (UI scale) and custom pivot/base", function()
  local r = rng(5)
  local poly = cases.random_convex(r, 7)
  local pars = parallelogram.decompose(poly)
  for _, cfg in ipairs({
    { root = matrix.affine_scale(1.5, 1.5) },
    { pivot = { x = 0, y = 0 } },
    { base = { x = 0, y = 0, w = 100, h = 100 } },
    { mode = "rotation", pivot = { x = 0.25, y = 0.75 } },
  }) do
    cfg.width, cfg.height = VW, VH
    local model = frame_solver.make_model(cfg)
    local sol, e = frame_solver.solve(pars, model)
    check(sol ~= nil and sol.max_corner_error < 1e-6, "custom model solves " .. (e and e.message or ""))
  end
end)

-- ======================================================== end to end (10.2 / 10.4 emulated)

test("end to end: random cases, frame intersection == polygon (vertex + pixel check)", function()
  local r = rng(2024)
  local n = tonumber(os.getenv and os.getenv("SEEDS") or nil) or 150
  local solved, max_frames, worst_vertex = 0, 0, 0
  local total_missing, total_extra = 0, 0
  for i = 1, n do
    local c = cases.random_case(r)
    local res = solve_case(c)
    if res.status == "ok" then
      solved = solved + 1
      if res.frame_count > max_frames then max_frames = res.frame_count end
      if res.verification.max_vertex_distance > worst_vertex then worst_vertex = res.verification.max_vertex_distance end
      local ns = res.diagnostics.strips
      check(res.frame_count >= math.floor((ns + 1) / 2) and res.frame_count <= ns, "frame count automatic #" .. i)
      if i % 5 == 0 then
        local miss, extra = raster_compare(res, 16)
        total_missing, total_extra = total_missing + miss, total_extra + extra
      end
    else
      check(res.code == "not_visible" or res.code == "degenerate_polygon", "only visibility failures allowed #" .. i .. ": " .. res.code .. " " .. res.message)
    end
  end
  check(solved > n * 0.5, "solved " .. solved .. "/" .. n)
  check(worst_vertex <= CORNER_TOL * 1e-3, string.format("vertex error %.3g px", worst_vertex))
  check(total_missing == 0, "missing pixels: " .. total_missing)
  check(total_extra == 0, "extra pixels: " .. total_extra)
end)

test("end to end: special cases (screen crossing, near plane, orthographic, 8-gon)", function()
  local list = cases.named_cases()
  for _, c in ipairs(list) do
    local res = solve_case(c)
    check(res.status == "ok", c.name .. ": " .. tostring(res.code) .. " " .. tostring(res.message))
    if res.status == "ok" then
      local miss, extra = raster_compare(res, 4)
      check(miss == 0 and extra == 0, string.format("%s: missing %d extra %d", c.name, miss, extra))
      check(res.verification.max_vertex_distance <= 1e-4, c.name .. " vertex distance")
      if c.near_edge_x then
        local on = 0
        for _, p in ipairs(res.polygon) do if math.abs(p.x - c.near_edge_x) < 1e-6 then on = on + 1 end end
        check(on == 2, c.name .. ": near-plane edge at x = " .. c.near_edge_x)
      end
      if c.reference then
        -- regression against the vertices recorded in the live session
        local worst = 0
        for _, rv in ipairs(c.reference) do
          local best = math.huge
          for _, p in ipairs(res.polygon) do best = math.min(best, vector.dist2(p, { x = rv[1], y = rv[2] })) end
          worst = math.max(worst, best)
        end
        check(worst <= CORNER_TOL, string.format("%s: max distance to live vertices %.3f px", c.name, worst))
      end
      if c.expect_vertices then
        check(res.vertex_count == c.expect_vertices, string.format("%s: %d vertices, want %d", c.name, res.vertex_count, c.expect_vertices))
      end
    end
  end
end)

test("end to end: frame options stay in a sane range", function()
  local r = rng(31337)
  local max_off, max_scale, max_shear = 0, 0, 0
  for i = 1, 200 do
    local res = solve_case(cases.random_case(r))
    if res.status == "ok" then
      for k = 1, #res.frames do
        local p = res.frames[k].params
        max_off = math.max(max_off, abs(p.XPositionOffset), abs(p.YPositionOffset))
        max_scale = math.max(max_scale, p.XScale, p.YScale)
        max_shear = math.max(max_shear, abs(p.XShear), abs(p.YShear))
      end
    end
  end
  check(max_shear < 89, string.format("max shear %.2f deg", max_shear))
  print(string.format("    (ranges over 200 cases: |offset| <= %.0f px, scale <= %.2f, |shear| <= %.1f deg)", max_off, max_scale, max_shear))
end)

-- ======================================================== portal (fake engine)

test("portal: applies chain with parents, options and read-back (fake engine)", function()
  local fake = cases.fake_engine()
  local res = solve_case(cases.named_cases()[1])
  check(res.status == "ok", "solved")
  local ok, chain = portal.apply(res, { prefix = "T_" })
  check(ok, "applied " .. (type(chain) == "table" and tostring(chain.message) or ""))
  for i = 1, res.frame_count do
    local o = fake.objects["T_" .. i]
    check(o ~= nil, "box " .. i .. " exists")
    if o then
      check(o.prop == "UIVerticalBox", "box prop type")
      local want_parent = (i == 1) and fake.objects["Portal UI Layer"] or fake.objects["T_" .. (i - 1)]
      check(o.parent == want_parent, "box " .. i .. " parent")
      near(o.float.XScale, res.frames[i].params.XScale, 1e-12, "XScale written")
      near(o.float.RotationOffset, res.frames[i].params.RotationOffset, 1e-12, "RotationOffset written")
    end
  end
  local pool = portal.pool_for_points(res.diagnostics.point_count)
  check(res.frame_count <= pool, "the solve fits its pool (" .. res.frame_count .. " of " .. pool .. " boxes)")
  local img = fake.objects["T_IMG"]
  check(img and img.parent == fake.objects["T_" .. pool], "image under the deepest pool box")
  -- engine emulation from the fake's stored options reproduces the polygon
  local params = {}
  for i = 1, res.frame_count do params[i] = fake.objects["T_" .. i].float end
  local abs_list = frame_solver.chain_absolute(params, res.model)
  local region = { { x = 0, y = 0 }, { x = VW, y = 0 }, { x = VW, y = VH }, { x = 0, y = VH } }
  for i = 1, #abs_list do region = polygon_clip.clip_halfplanes(region, polygon.halfplanes(frame_solver.rect_corners(abs_list[i], res.model.base))) end
  check(polygon.mutual_distance(polygon.normalize(region), res.polygon) < 1e-4, "stored options reproduce the polygon")
  -- a shorter solve keeps every box: the spares come back to the identity transform
  local res2 = solve_case(cases.named_cases()[2])
  if res2.frame_count < res.frame_count then
    portal.apply(res2, { prefix = "T_" })
    for i = res2.frame_count + 1, pool do
      local o = fake.objects["T_" .. i]
      check(o ~= nil, "spare box " .. i .. " still exists")
      if o then
        for k = 1, #frame_solver.PARAM_NAMES do
          local nm = frame_solver.PARAM_NAMES[k]
          near(o.float[nm], portal.IDENTITY_PARAMS[nm], 1e-12, "spare " .. i .. "." .. nm)
        end
      end
    end
  end
  -- invalid result is never written
  local before = fake.writes
  local bad = { status = "ok", frames = { { params = { XScale = 0 / 0, YScale = 1, XShear = 0, YShear = 0, RotationOffset = 0, XPositionOffset = 0, YPositionOffset = 0 } } }, image = res.image }
  local ok3 = portal.apply(bad, { prefix = "T_" })
  check(not ok3 and fake.writes == before, "no writes for an invalid result")
  -- spawn quota is reported
  fake.quota = 0
  portal.remove_chain("T_")
  local ok4, e4 = portal.apply(res, { prefix = "T_" })
  check(not ok4 and e4.code == "spawn_quota", "spawn quota reported")
  cases.uninstall()
end)

-- ======================================================== content image restore

local function P(t)
  local p = { XScale = 1, YScale = 1, XShear = 0, YShear = 0, RotationOffset = 0, XPositionOffset = 0, YPositionOffset = 0 }
  for k, v in pairs(t or {}) do p[k] = v end
  return p
end

local function image_abs(parents, img_params, model)
  local all = {}
  for i = 1, #parents do all[i] = parents[i] end
  all[#all + 1] = img_params
  local ch = frame_solver.chain_absolute(all, model)
  return ch[#ch]
end

test("image restore: parent scale 2 -> image scale 0.5 (user example)", function()
  local r = main.restore_image({ P({ XScale = 2, YScale = 2 }) }, { width = VW, height = VH })
  check(r.status == "ok", "solved")
  local p = r.image.params
  near(p.XScale, 0.5, 1e-12, "XScale"); near(p.YScale, 0.5, 1e-12, "YScale")
  near(p.XShear, 0, 1e-9, "XShear"); near(p.RotationOffset, 0, 1e-9, "rotation")
  near(p.XPositionOffset, 0, 1e-9, "x offset"); near(p.YPositionOffset, 0, 1e-9, "y offset")
end)

test("image restore: single-option parents invert as expected", function()
  local m = { width = VW, height = VH }
  local r = main.restore_image({ P({ RotationOffset = 30 }) }, m)
  near(r.image.params.RotationOffset, -30, 1e-9, "rotation 30 -> -30")
  near(r.image.params.XScale, 1, 1e-12, "no scale")
  near(r.image.params.XShear, 0, 1e-9, "no shear")
  r = main.restore_image({ P({ XScale = 4, YScale = 0.25 }) }, m)
  near(r.image.params.XScale, 0.25, 1e-12, "XScale 4 -> 0.25"); near(r.image.params.YScale, 4, 1e-12, "YScale 0.25 -> 4")
  r = main.restore_image({ P({ XPositionOffset = 100, YPositionOffset = -40 }) }, m)
  near(r.image.params.XPositionOffset, -100, 1e-9, "offset 100 -> -100"); near(r.image.params.YPositionOffset, 40, 1e-9, "offset")
  -- offset under a scaled parent: NOT simply -offset; the parent scale applies to it
  r = main.restore_image({ P({ XScale = 2, YScale = 2, XPositionOffset = 100 }) }, m)
  near(r.image.params.XPositionOffset, -50, 1e-9, "offset 100 with scale 2 -> -50 in the parent's units")
end)

test("image restore: mixed chains render the image unchanged; per-option inversion does not", function()
  local r = rng(8080)
  local model = frame_solver.make_model({ width = VW, height = VH })
  local naive_worst = 0
  for i = 1, 200 do
    local parents = {}
    for k = 1, 1 + (i % 4) do
      parents[k] = P({ XScale = 0.3 + 2 * r(), YScale = 0.3 + 2 * r(), XShear = (r() - 0.5) * 80, YShear = (r() - 0.5) * 80,
                       RotationOffset = (r() - 0.5) * 360, XPositionOffset = (r() - 0.5) * 800, YPositionOffset = (r() - 0.5) * 800 })
    end
    local res = main.restore_image(parents, { width = VW, height = VH })
    if res.status == "ok" then
      local A = image_abs(parents, res.image.params, model)
      check(matrix.affine_max_diff(A, matrix.affine_identity()) < 1e-6, "image absolute == identity #" .. i)
      -- naive: invert every option of every parent and add them up
      local nv = P({ XScale = 1, YScale = 1 })
      for k = 1, #parents do
        local q = parents[k]
        nv.XScale, nv.YScale = nv.XScale / q.XScale, nv.YScale / q.YScale
        nv.XShear, nv.YShear = nv.XShear - q.XShear, nv.YShear - q.YShear
        nv.RotationOffset = nv.RotationOffset - q.RotationOffset
        nv.XPositionOffset, nv.YPositionOffset = nv.XPositionOffset - q.XPositionOffset, nv.YPositionOffset - q.YPositionOffset
      end
      local An = image_abs(parents, nv, model)
      local c = frame_solver.rect_corners(An, model.base)
      local d = math.max(vector.dist2(c[1], { x = 0, y = 0 }), vector.dist2(c[3], { x = VW, y = VH }))
      if d > naive_worst then naive_worst = d end
    else
      check(res.code == "invalid_shear" or res.code == "invalid_scale", "only range errors allowed: " .. tostring(res.code))
    end
  end
  check(naive_worst > 10, string.format("per-option inversion misplaces the image (worst %.0f px)", naive_worst))
end)

test("image restore: fragment of the original image is shown in place", function()
  -- every screen pixel inside the visible region samples the image at the same pixel
  for _, c in ipairs(cases.named_cases()) do
    local res = solve_case(c)
    if res.status == "ok" then
      local params = {}
      for i = 1, #res.frames do params[i] = res.frames[i].params end
      local A = image_abs(params, res.image.params, res.model)
      local inv = matrix.affine_inverse(A)
      for k = 1, #res.polygon do
        local uv = matrix.affine_apply(inv, res.polygon[k])
        check(vector.dist2(uv, res.polygon[k]) < 1e-6, c.name .. ": image pixel == screen pixel at vertex " .. k)
      end
    end
  end
end)

test("image restore: image_rect places the original image in a sub-rectangle", function()
  local rect = { x = 200, y = 100, w = 800, h = 450 }
  local res = main.solve({ points = cases.named_cases()[1].points, camera = cases.named_cases()[1].camera,
    projection = cases.named_cases()[1].projection, viewport = { width = VW, height = VH },
    options = { model = { image_rect = rect } } })
  check(res.status == "ok", "solved")
  local params = {}
  for i = 1, #res.frames do params[i] = res.frames[i].params end
  local A = image_abs(params, res.image.params, res.model)
  local cs = frame_solver.rect_corners(A, res.model.image_base)
  near(cs[1].x, 200, 1e-6, "TL x"); near(cs[1].y, 100, 1e-6, "TL y")
  near(cs[3].x, 1000, 1e-6, "BR x"); near(cs[3].y, 550, 1e-6, "BR y")
end)

test("image restore: adapter on a hand-built hierarchy (fake engine)", function()
  local fake = cases.fake_engine()
  local layer = fake.objects["UI Layer"]
  local a = fake.api.wl_editor_spawn_prop("UIVerticalBox", "Box A")
  local b = fake.api.wl_editor_spawn_prop("UIVerticalBox", "Box B")
  fake.api.wl_set_object_parent(a, layer); fake.api.wl_set_object_parent(b, a)
  local pa = P({ XScale = 2, YScale = 2, RotationOffset = 20, XPositionOffset = 50 })
  local pb = P({ XScale = 0.7, YScale = 1.3, XShear = 15, YPositionOffset = -30 })
  for k, v in pairs(pa) do a.float[k] = v end
  for k, v in pairs(pb) do b.float[k] = v end
  local ok, res = portal.restore_image({ boxes = { "Box A", "Box B" }, image = "Picture",
    image_options = { string = { Image = "my_texture" } } })
  check(ok, "restored " .. (type(res) == "table" and tostring(res.message) or ""))
  local img = fake.objects["Picture"]
  check(img and img.parent == b, "image under the deepest box")
  check(img and img.string and img.string.Image == "my_texture", "extra image option written")
  check(img and next(img.color) == nil, "no tint when image_options are given")
  local model = frame_solver.make_model({ width = VW, height = VH })
  local A = image_abs({ pa, pb }, img.float, model)
  check(matrix.affine_max_diff(A, matrix.affine_identity()) < 1e-6, "image renders unchanged")
  -- prefix form on a solved chain
  local r2 = solve_case(cases.named_cases()[1])
  portal.apply(r2, { prefix = "Q_" })
  local ok2, res2 = portal.restore_image({ prefix = "Q_" })
  check(ok2 and math.abs(res2.params.XScale - r2.image.params.XScale) < 1e-9, "prefix form matches main.solve")
  cases.uninstall()
end)

local function four_point_fake()
  local fake = cases.fake_engine()
  local pts = { point_001 = { x = 400, y = -120, z = -60 }, point_002 = { x = 460, y = 90, z = -40 },
                point_003 = { x = 430, y = 100, z = 80 }, point_004 = { x = 370, y = -110, z = 60 } }
  for n, p in pairs(pts) do local o = fake.api.wl_editor_spawn_prop("Point", n); o.pos = p end
  fake.api.wl_get_object_position = function(o) return o.pos end
  fake.api.wl_get_camera_position = function() return { x = 0, y = 0, z = 0 } end
  fake.api.wl_get_camera_rotation = function() return { x = 0, y = 0, z = 0 } end
  return fake
end

test("portal: game functions are called directly as globals; engine errors are reported", function()
  portal.clear_cache()
  local fake = four_point_fake()
  check(fake.api == _G, "fake engine lives in the global context, like the game")
  local r1 = portal.update({ projection = { type = "perspective", fov_deg = 90, near = 1 } })
  check(r1.status == "ok", "runs without any api option: " .. tostring(r1.code) .. " " .. tostring(r1.message))
  check(fake.objects["PRJ_IMG"] ~= nil, "chain applied")
  -- an engine error is reported as engine_error with the original message
  local real = wl_get_object_position
  wl_get_object_position = function() error("boom") end
  local r2 = portal.update({ projection = { type = "perspective", fov_deg = 90, near = 1 } })
  check(r2.status == "error" and r2.code == "engine_error" and r2.message:find("boom", 1, true) ~= nil,
    "engine error surfaced: " .. tostring(r2.code) .. " " .. tostring(r2.message))
  wl_get_object_position = real
  -- a missing game function is an engine_error that names it
  wl_get_ui_scale = nil
  local r3 = portal.update({ projection = { type = "perspective", fov_deg = 90, near = 1 } })
  check(r3.status == "error" and r3.code == "engine_error" and r3.message:find("wl_get_ui_scale", 1, true) ~= nil,
    "missing function named: " .. tostring(r3.message))
  cases.uninstall()
end)

test("portal: game functions bound as callable objects (not Lua functions)", function()
  -- in the game type(wl_get_object) is not "function" (C++ binding); emulate
  -- that with callable tables
  portal.clear_cache()
  local fake = four_point_fake()
  local names = {}
  for k, f in pairs(_G) do
    if type(k) == "string" and k:sub(1, 3) == "wl_" and type(f) == "function" then names[#names + 1] = k end
  end
  for i = 1, #names do
    local f = _G[names[i]]
    _G[names[i]] = setmetatable({}, { __call = function(_, ...) return f(...) end })
  end
  check(type(wl_get_object) ~= "function", "emulated binding is not a Lua function")
  local r = portal.update({ projection = { type = "perspective", fov_deg = 90, near = 1 } })
  check(r.status == "ok", "callable objects accepted: " .. tostring(r.code) .. " " .. tostring(r.message))
  check(fake.objects["PRJ_IMG"] ~= nil, "chain applied through callable objects")
  cases.uninstall()
end)

-- ======================================================== engine float32 inputs
-- The engine stores single precision, so every number that reaches the solver
-- (object positions, camera position/rotation, UI scale) and every float option
-- it keeps comes back rounded to a 24-bit mantissa. This is the real in-game
-- rounding path: vector.lua is pure Lua, and the old mock rounded a vector
-- backend the game no longer uses.

test("float32 engine inputs: every named scene solves through portal.update", function()
  local list = cases.named_cases()
  local ok_count, worst_self, worst_corner, worst_stored = 0, 0, 0, 0
  for _, c in ipairs(list) do
    local fake = cases.fake_engine()
    local names = {}
    for k = 1, #c.points do
      names[k] = string.format("pt_%03d", k)
      local o = fake.api.wl_editor_spawn_prop("Point", names[k]); o.pos = c.points[k]
    end
    fake.api.wl_get_object_position = function(o) return o.pos end
    fake.api.wl_get_camera_position = function() return c.camera.position end
    -- the game answers (roll, pitch, yaw) in (x, y, z); portal.read_camera converts
    fake.api.wl_get_camera_rotation = function()
      local rot = c.camera.rotation
      return { x = rot.roll or 0, y = rot.pitch or 0, z = rot.yaw or 0 }
    end
    cases.float32_engine()   -- every engine value and stored float option: float32
    local r = portal.update({ point_names = names, projection = c.projection, prefix = "F32_" })
    check(r.status == "ok", c.name .. ": " .. tostring(r.code) .. " " .. tostring(r.message))
    if r.status == "ok" then
      ok_count = ok_count + 1
      if r.verification.max_vertex_distance > worst_self then worst_self = r.verification.max_vertex_distance end
      if r.diagnostics.max_corner_error > worst_corner then worst_corner = r.diagnostics.max_corner_error end
      check(r.verification.max_vertex_distance <= main.VERIFY_TOL, c.name .. ": self-check within VERIFY_TOL")
      check(r.diagnostics.max_corner_error <= 1e-4, c.name .. ": frame corners within 1e-4 px")
      -- decode the options the engine really kept: the chain still cuts the polygon
      local params = {}
      for i = 1, r.frame_count do params[i] = fake.objects["F32_" .. i].float end
      local abs_list = frame_solver.chain_absolute(params, r.model)
      local region = { { x = 0, y = 0 }, { x = VW, y = 0 }, { x = VW, y = VH }, { x = 0, y = VH } }
      for i = 1, #abs_list do
        region = polygon_clip.clip_halfplanes(region,
          polygon.halfplanes(frame_solver.rect_corners(abs_list[i], r.model.base)))
      end
      local rpoly = polygon.normalize(region)
      local d = rpoly and polygon.mutual_distance(r.polygon, rpoly) or math.huge
      if d > worst_stored then worst_stored = d end
      check(d <= main.VERIFY_TOL, string.format("%s: stored float32 options reproduce the cut (%.2g px)", c.name, d))
    end
    cases.uninstall()
  end
  print(string.format("    (float32 engine inputs: %d/%d scenes ok, worst self-check %.2g px, worst corner %.2g px, stored chain %.2g px)",
    ok_count, #list, worst_self, worst_corner, worst_stored))
  check(ok_count == #list, "float32 engine inputs solve every named scene")
end)

local function fake_with_points(pts)
  portal.clear_cache()
  local fake = cases.fake_engine()
  for n, p in pairs(pts) do local o = fake.api.wl_editor_spawn_prop("Point", n); o.pos = p end
  fake.api.wl_get_object_position = function(o) return o.pos end
  fake.api.wl_get_camera_position = function() return { x = 0, y = 0, z = 0 } end
  fake.api.wl_get_camera_rotation = function() return { x = 0, y = 0, z = 0 } end
  return fake
end

test("portal: content layer is a UIRenderTarget with RenderWidth/RenderHeight, default color", function()
  local fake = fake_with_points({ point_001 = { x = 400, y = -120, z = -60 }, point_002 = { x = 460, y = 90, z = -40 },
                                  point_003 = { x = 430, y = 100, z = 80 }, point_004 = { x = 370, y = -110, z = 60 } })
  local r = portal.update({ projection = { type = "perspective", fov_deg = 90, near = 1 },
    image_options = { string = { ReferenceCamera = "X", URL = "http://x", Tag = "kept" } } })
  check(r.status == "ok", "solved: " .. tostring(r.code))
  local img = fake.objects["PRJ_IMG"]
  check(img and img.prop == "UIRenderTarget", "content prop is UIRenderTarget")
  check(img and img.int.RenderWidth == 1920 and img.int.RenderHeight == 1080, "RenderWidth/RenderHeight integers")
  check(img and img.float.WidthOverride == nil and img.float.HeightOverride == nil, "no WidthOverride/HeightOverride")
  check(img and next(img.color) == nil, "color not written (default white)")
  check(img and img.string and img.string.ReferenceCamera == nil and img.string.URL == nil, "ReferenceCamera/URL untouched")
  check(img and img.string and img.string.Tag == "kept", "other extra options still written")
  near(img.float.XScale, r.image.params.XScale, 1e-12, "inverse transform written")
  cases.uninstall()
end)

test("portal: chain hidden when all points are behind the view, shown again later", function()
  local front = { point_001 = { x = 400, y = -120, z = -60 }, point_002 = { x = 460, y = 90, z = -40 },
                  point_003 = { x = 430, y = 100, z = 80 }, point_004 = { x = 370, y = -110, z = 60 } }
  local fake = fake_with_points(front)
  local proj = { type = "perspective", fov_deg = 90, near = 1 }
  local r1 = portal.update({ projection = proj })
  check(r1.status == "ok", "first apply ok")
  check(fake.objects["PRJ_1"].visible == true and fake.objects["PRJ_IMG"].visible == true, "visible after apply")
  -- move every point behind the camera
  for n, p in pairs(front) do fake.objects[n].pos = { x = -p.x, y = p.y, z = p.z } end
  local r2 = portal.update({ projection = proj })
  check(r2.status == "error" and r2.code == "not_visible" and r2.behind_camera == 4, "not_visible with 4 behind")
  check(r2.hidden == true, "result says hidden")
  check(fake.objects["PRJ_1"].visible == false and fake.objects["PRJ_IMG"].visible == false, "chain hidden recursively")
  -- only partly behind: not hidden by this rule
  for n, p in pairs(front) do fake.objects[n].pos = p end
  local r3 = portal.update({ projection = proj })
  check(r3.status == "ok" and fake.objects["PRJ_1"].visible == true and fake.objects["PRJ_IMG"].visible == true, "shown again")
  -- off to the side (not behind): reported, chain not hidden
  for n, p in pairs(front) do fake.objects[n].pos = { x = p.x, y = p.y + 5000, z = p.z } end
  local r4 = portal.update({ projection = proj })
  check(r4.code == "not_visible" and r4.hidden == nil and fake.objects["PRJ_1"].visible == true, "outside frustum sideways is not 'behind'")
  cases.uninstall()
end)


-- ================================================= 2026-12-04 tasks

-- ground truth by ray casting: pixel ray hits the polygon plane at t > 0 inside the polygon
local function ray_truth(points3, cam, proj, x, y)
  local B = projection.camera_basis(cam)
  local P = projection.build(proj, { width = VW, height = VH })
  local nx, ny = x / VW * 2 - 1, 1 - y / VH * 2
  local d = vector.add3(B.f, vector.add3(vector.scale3(B.r, nx / P.kx), vector.scale3(B.u, ny / P.ky)))
  local ordered, info = projection.validate_points(points3)
  local nrm = info.normal
  local den = vector.dot3(d, nrm)
  if abs(den) < 1e-12 then return false end
  local t = vector.dot3(vector.sub3(info.centroid, B.pos), nrm) / den
  if t <= 0 then return false end
  local h = vector.add3(B.pos, vector.scale3(d, t))
  local n = #ordered
  for i = 1, n do
    local a, b = ordered[i], ordered[i % n + 1]
    if vector.dot3(vector.cross3(vector.sub3(b, a), vector.sub3(h, a)), nrm) < 0 then return false end
  end
  return true
end

local function inside2(poly, x, y)
  if #poly < 3 then return false end
  for i = 1, #poly do
    local a, b = poly[i], poly[i % #poly + 1]
    if (b.x - a.x) * (y - a.y) - (b.y - a.y) * (x - a.x) < 0 then return false end
  end
  return true
end

local function coverage_mismatch(pts, cam, proj)
  local r = main.solve({ points = pts, camera = cam, projection = proj, viewport = { width = VW, height = VH } })
  if r.status ~= "ok" then return nil, r end
  local reg = polygon.normalize((main.reconstruct(r))) or {}
  local bad, tot, cover = 0, 0, 0
  for y = 7, VH, 15 do
    for x = 7, VW, 15 do
      local a = ray_truth(pts, cam, { type = "perspective", fov_deg = proj.fov_deg or 90, near = 1 }, x, y)
      local b = inside2(reg, x, y)
      tot = tot + 1
      if a then cover = cover + 1 end
      if a ~= b then
        -- samples within 1 px of an edge are not counted (sampling noise)
        local close = false
        for i = 1, #reg do
          local p, q = reg[i], reg[i % #reg + 1]
          local ex, ey = q.x - p.x, q.y - p.y
          local l = math.sqrt(ex * ex + ey * ey)
          if l > 0 and abs(ex * (y - p.y) - ey * (x - p.x)) / l < 1 then close = true end
        end
        if not close then bad = bad + 1 end
      end
    end
  end
  return bad / tot, r, cover / tot
end

test("task 1: camera a few cm from the portal plane next to a corner, 3 points behind", function()
  -- vertical portal in plane x = 300, corner (300,0,0); camera close to it, looking away from the portal body
  local pts = { { x = 300, y = 0, z = 0 }, { x = 300, y = 200, z = 0 }, { x = 300, y = 200, z = 200 }, { x = 300, y = 0, z = 200 } }
  local worst_new, worst_old = 0, 0
  for _, dist in ipairs({ 0.5, 3, 8, 30 }) do
    for _, ang in ipairs({ { -35, -60, 0 }, { -20, -80, 15 }, { -50, -40, -10 } }) do
      local cam = { position = { x = 300 - dist, y = 15, z = 15 }, rotation = { pitch = ang[1], yaw = ang[2], roll = ang[3] } }
      local B = projection.camera_basis(cam)
      local behind = 0
      for i = 1, 4 do if projection.to_view(B, pts[i]).z <= 0 then behind = behind + 1 end end
      local m, r, cover = coverage_mismatch(pts, cam, { type = "perspective", fov_deg = 90 })
      if m == nil then
        -- not visible must mean the ray casting sees nothing either
        local hits = 0
        for y = 7, VH, 15 do for x = 7, VW, 15 do
          if ray_truth(pts, cam, { type = "perspective", fov_deg = 90, near = 1 }, x, y) then hits = hits + 1 end
        end end
        check(r.code == "not_visible" and hits == 0, string.format("dist %.1f: %s, ray hits %d", dist, tostring(r.code), hits))
      end
      if m then
        if m > worst_new then worst_new = m end
        check(m < 0.001, string.format("dist %.1f angles %d/%d/%d: %d behind, covers %.1f%%, mismatch %.3f%%",
          dist, ang[1], ang[2], ang[3], behind, 100 * cover, 100 * m))
      end
      local mo = coverage_mismatch(pts, cam, { type = "perspective", fov_deg = 90, near = 10 })
      if mo and mo > worst_old then worst_old = mo end
    end
  end
  check(worst_old > 0.1, string.format("old near = 10 reproduces the bug (worst mismatch %.1f%%)", 100 * worst_old))
  print(string.format("    (portal corner: worst mismatch %.3f%% with default near %.2g, %.1f%% with near 10)",
    100 * worst_new, projection.DEFAULT_NEAR, 100 * worst_old))
end)

local function regular_ngon(n, cx, size, phase)
  local pts = {}
  for k = 1, n do
    local a = 2 * math.pi * (k - 1) / n + (phase or 0)
    pts[k] = { x = cx, y = size * math.cos(a), z = size * math.sin(a) * 0.8 }
  end
  return pts
end

test("task 2: N >= 3 points (3, 5, 6, 8, 12) solve exactly, any order", function()
  local rng = cases.rng(4242)
  local counts, worst, max_frames = 0, 0, {}
  for _, n in ipairs({ 3, 5, 6, 8, 12 }) do
    max_frames[n] = 0
    for trial = 1, 40 do
      local pts = regular_ngon(n, 0, 60 + 200 * rng(), rng() * 6)
      -- random rigid placement in front of / around the camera
      local yaw, pitch, dist = rng() * 360, (rng() - 0.5) * 120, 40 + 400 * rng()
      local cam = { position = { x = -dist, y = (rng() - 0.5) * 300, z = (rng() - 0.5) * 300 },
                    rotation = { pitch = (rng() - 0.5) * 60, yaw = (rng() - 0.5) * 80, roll = (rng() - 0.5) * 40 } }
      -- shuffle the input order
      for i = #pts, 2, -1 do local j = 1 + math.floor(rng() * i); pts[i], pts[j] = pts[j], pts[i] end
      local r = main.solve({ points = pts, camera = cam, projection = { type = "perspective", fov_deg = 90 },
                             viewport = { width = VW, height = VH } })
      if r.status == "ok" then
        counts = counts + 1
        if r.verification.max_vertex_distance > worst then worst = r.verification.max_vertex_distance end
        if r.frame_count > max_frames[n] then max_frames[n] = r.frame_count end
        check(r.diagnostics.point_count == n, "point count reported")
        if trial <= 8 then
          local m = coverage_mismatch(pts, cam, { type = "perspective", fov_deg = 90 })
          check(m and m < 0.001, string.format("%d-gon trial %d matches ray casting (%.3f%%)", n, trial, 100 * (m or 1)))
        end
      else
        check(r.code == "not_visible" or r.code == "degenerate_polygon", n .. "-gon: only 'not visible' may fail, got " .. tostring(r.code))
      end
    end
  end
  check(counts > 120, "most random N-gons visible (" .. counts .. ")")
  check(worst <= main.VERIFY_TOL, string.format("worst vertex error %.2g px", worst))
  print(string.format("    (N-gons: %d solved, max frames 3:%d 5:%d 6:%d 8:%d 12:%d, worst %.1e px)",
    counts, max_frames[3], max_frames[5], max_frames[6], max_frames[8], max_frames[12], worst))
end)

local function fake_with_ngon(n, layer_parent)
  local fake = cases.fake_engine()
  local pts = regular_ngon(n, 300, 80, 0.3)
  for k = 1, n do
    local o = fake.api.wl_editor_spawn_prop("Point", string.format("point_%03d", k)); o.pos = pts[k]
    if layer_parent then o.parent = layer_parent end
  end
  fake.api.wl_get_object_position = function(o) return o.pos end
  fake.api.wl_get_camera_position = function() return { x = 0, y = 0, z = 0 } end
  fake.api.wl_get_camera_rotation = function() return { x = 0, y = 0, z = 0 } end
  return fake
end

-- The pool shape: boxes 1..pool nested under the layer, the image under box
-- pool, nothing above the pool, and the spares (frames+1..pool) hold the identity
-- transform, so they cut nothing.
local function chain_ok(fake, layer_name, prefix, frames, pool)
  local layer = fake.objects[layer_name]
  if not layer then return false, "no layer" end
  local parent = layer
  for i = 1, pool do
    local b = fake.api.wl_get_object_below(prefix .. i, layer)
    if not b or b.parent ~= parent then return false, "box " .. i end
    parent = b
  end
  local img = fake.api.wl_get_object_below(prefix .. "IMG", layer)
  if not img or img.parent ~= parent then return false, "image" end
  if fake.api.wl_get_object_below(prefix .. (pool + 1), layer) then return false, "box above the pool" end
  for i = frames + 1, pool do
    local o = fake.api.wl_get_object_below(prefix .. i, layer)
    for k = 1, #frame_solver.PARAM_NAMES do
      local nm = frame_solver.PARAM_NAMES[k]
      if not (o.float and o.float[nm] == portal.IDENTITY_PARAMS[nm]) then
        return false, "spare " .. i .. "." .. nm
      end
    end
  end
  return true
end

test("task 2: portal.update finds point_001..point_00N and resizes the chain", function()
  portal.clear_cache()
  local fake = fake_with_ngon(8)
  local r = portal.update({})
  check(r.status == "ok", "8 points solved: " .. tostring(r.code) .. " " .. tostring(r.message))
  check(#r.point_names == 8, "8 points discovered")
  check(chain_ok(fake, "Portal UI Layer", "PRJ_", r.frame_count, r.pool_size), "chain built for 8 points")
  local frames8, spawned8 = r.frame_count, fake.spawned
  -- remove points 4..8: a triangle is left
  for k = 4, 8 do fake.api.wl_editor_delete_object(fake.objects[string.format("point_%03d", k)]) end
  local r3 = portal.update({})
  check(r3.status == "ok" and #r3.point_names == 3, "triangle solved")
  check(chain_ok(fake, "Portal UI Layer", "PRJ_", r3.frame_count, r3.pool_size), "chain shrunk to " .. r3.frame_count .. " boxes")
  check(r3.frame_count <= frames8, "fewer or equal boxes for the triangle")
  check(fake.spawned == spawned8, "objects reused, nothing spawned")
  -- 2 points: clear error
  fake.api.wl_editor_delete_object(fake.objects["point_003"])
  local r2 = portal.update({})
  check(r2.status == "error" and r2.code == "invalid_points", "2 points rejected")
  cases.uninstall()
end)

-- ======================================================== box pool

local function points_of(name)
  for _, c in ipairs(cases.named_cases()) do
    if c.name == name then return c.points end
  end
  return nil
end

-- an identity box for the emulation tables (must match portal.IDENTITY_PARAMS)
local function identity()
  local p = {}
  for k = 1, #frame_solver.PARAM_NAMES do
    p[frame_solver.PARAM_NAMES[k]] = portal.IDENTITY_PARAMS[frame_solver.PARAM_NAMES[k]]
  end
  return p
end

test("pool: one fixed pool; spares are identity and cut nothing; reshaping costs no props", function()
  local p2, p1 = points_of("tilted_inside"), points_of("diamond_8")   -- 2 boxes, then 1 box
  local fake = fake_with_points({ point_001 = p2[1], point_002 = p2[2], point_003 = p2[3], point_004 = p2[4] })
  local props0 = fake.spawned
  local r1 = portal.update({ projection = { type = "perspective", fov_deg = 90, near = 1 } })
  check(r1.status == "ok", "first solve: " .. tostring(r1.code) .. " " .. tostring(r1.message))
  local pool = portal.pool_for_points(4)
  check(r1.pool_size == pool, "the result announces the pool (" .. tostring(r1.pool_size) .. ")")
  check(r1.frame_count == 2, "this scene uses two of the pool boxes (" .. r1.frame_count .. ")")
  check(fake.spawned - props0 == pool + 2, "layer + pool boxes + render target created once (" .. (fake.spawned - props0) .. " props)")
  check(chain_ok(fake, "Portal UI Layer", "PRJ_", r1.frame_count, pool), "pool chain shape: nesting, image under box " .. pool)
  -- emulate the WHOLE pool chain: the used boxes carry the solved transforms, the
  -- spares the identity; the visible region must still be the polygon, and the
  -- image must land exactly where it would without any parent.
  local params = {}
  for i = 1, pool do params[i] = (i <= r1.frame_count) and fake.objects["PRJ_" .. i].float or identity() end
  local abs_list = frame_solver.chain_absolute(params, r1.model)
  local region = { { x = 0, y = 0 }, { x = VW, y = 0 }, { x = VW, y = VH }, { x = 0, y = VH } }
  for i = 1, #abs_list do
    region = polygon_clip.clip_halfplanes(region, polygon.halfplanes(frame_solver.rect_corners(abs_list[i], r1.model.base)))
  end
  check(polygon.mutual_distance(polygon.normalize(region), r1.polygon) < 1e-4, "the pool chain still cuts the polygon")
  check(matrix.affine_max_diff(image_abs(params, r1.image.params, r1.model), matrix.affine_identity()) < 1e-6,
    "the image renders at its own place through the whole pool")
  -- reshape 2 -> 1: same props, box 2 back to identity, deeper spares untouched
  local spawned_before = fake.spawned
  for k = 1, 4 do fake.objects[string.format("point_%03d", k)].pos = p1[k] end
  local r2 = portal.update({ projection = { type = "perspective", fov_deg = 90, near = 1 } })
  check(r2.status == "ok" and r2.frame_count == 1, "reshape to one box: " .. tostring(r2.code))
  check(fake.spawned == spawned_before, "the reshape created no prop")
  near(fake.objects["PRJ_2"].float.XScale, portal.IDENTITY_PARAMS.XScale, 1e-12, "box 2 reset to identity")
  near(fake.objects["PRJ_2"].float.RotationOffset, 0, 1e-12, "box 2 rotation reset")
  near(fake.objects["PRJ_3"].float.XScale, 1, 1e-12, "spare box 3 was never used, left as spawned")
  check(chain_ok(fake, "Portal UI Layer", "PRJ_", 1, pool), "pool chain shape after the reshape")
  -- steady state: the same solve again writes only the used box and the image
  local w = fake.writes
  portal.update({ projection = { type = "perspective", fov_deg = 90, near = 1 } })
  check(fake.writes - w == 7 * (1 + 1), "steady state: 7 writes per used box + image, spares cost nothing (" .. (fake.writes - w) .. ")")
  -- reshape back up reuses the very same box
  for k = 1, 4 do fake.objects[string.format("point_%03d", k)].pos = p2[k] end
  local r3 = portal.update({ projection = { type = "perspective", fov_deg = 90, near = 1 } })
  check(r3.status == "ok" and r3.frame_count == 2, "back to two boxes")
  check(fake.spawned == spawned_before, "still nothing new spawned")
  cases.uninstall()
end)

test("pool: pool_too_small is reported, and no prop is created for it", function()
  local fake = cases.fake_engine()
  local res = solve_case(cases.named_cases()[1])
  local many = {}
  for k, v in pairs(res) do many[k] = v end
  local n = portal.pool_for_points(res.diagnostics.point_count) + 2
  many.frames = {}
  for i = 1, n do many.frames[i] = { params = P({ XScale = 1, YScale = 1 }) } end
  local before = fake.spawned
  local ok, e = portal.apply(many, { prefix = "E_" })
  check(not ok and e.code == "pool_too_small", "reported as pool_too_small: " .. tostring(e and e.code))
  check(fake.spawned == before, "nothing was created for an impossible result")
  cases.uninstall()
end)

test("pool: the bound points + 4 is never exceeded", function()
  local r = cases.rng(4242)
  local solved, worst = 0, 0
  for i = 1, 1500 do
    local c = cases.random_case(r)
    local res = main.solve({ points = c.points, camera = c.camera, projection = c.projection,
      viewport = { width = VW, height = VH } })
    if res.status == "ok" then
      solved = solved + 1
      check(res.frame_count <= portal.pool_for_points(res.diagnostics.point_count),
        "frame_count " .. res.frame_count .. " over the pool for " .. res.diagnostics.point_count .. " points")
      if res.frame_count > worst then worst = res.frame_count end
    end
  end
  print(string.format("    (box pool: %d random scenes, worst frame_count %d, pool for 4 points %d)",
    solved, worst, portal.pool_for_points(4)))
end)

test("task 3: deleted portal layer is spawned again with the whole chain", function()
  for _, cascade in ipairs({ true, false }) do
    portal.clear_cache()
    local fake = fake_with_ngon(4)
    fake.cascade = cascade
    local r = portal.update({})
    check(r.status == "ok", "first run")
    local layer1 = fake.objects["Portal UI Layer"]
    check(layer1 and layer1.prop == "UILayer", "layer spawned as UILayer named 'Portal UI Layer'")
    fake.api.wl_editor_delete_object(layer1)
    local r2 = portal.update({})
    check(r2.status == "ok", "run after the layer was deleted (cascade " .. tostring(cascade) .. ")")
    local layer2 = fake.objects["Portal UI Layer"]
    check(layer2 and layer2 ~= layer1 and not layer2.deleted, "new layer")
    check(chain_ok(fake, "Portal UI Layer", "PRJ_", r2.frame_count, r2.pool_size), "whole chain rebuilt under the new layer")
  end
  cases.uninstall()
end)

test("task 3: two portals with their own layers and the same prefix", function()
  portal.clear_cache()
  local fake = cases.fake_engine()
  fake.api.wl_get_object_position = function(o) return o.pos end
  fake.api.wl_get_camera_position = function() return { x = 0, y = 0, z = 0 } end
  fake.api.wl_get_camera_rotation = function() return { x = 0, y = 0, z = 0 } end
  -- both portals use the names point_001 ... below their own parent object
  local ga = fake.api.wl_editor_spawn_prop("Group", "Portal A points")
  local pa = regular_ngon(4, 300, 80, 0.3)
  for k = 1, 4 do
    local o = fake.new("Point", string.format("point_%03d", k)); o.pos = pa[k]; o.parent = ga
  end
  local group = fake.api.wl_editor_spawn_prop("Group", "Portal B points")
  local pb = regular_ngon(6, 250, 60, 0)
  for k = 1, 6 do
    local o = fake.new("Point", string.format("point_%03d", k)); o.pos = pb[k]; o.parent = group
  end
  local ra = portal.update({ layer = "Portal A", points_parent = "Portal A points" })
  local rb = portal.update({ layer = "Portal B", points_parent = "Portal B points" })
  check(ra.status == "ok" and rb.status == "ok", "both portals solved")
  check(#ra.point_names == 4 and #rb.point_names == 6, "each portal found its own points (4 and 6) below its parent")
  check(chain_ok(fake, "Portal A", "PRJ_", ra.frame_count, ra.pool_size), "portal A chain below its layer")
  check(chain_ok(fake, "Portal B", "PRJ_", rb.frame_count, rb.pool_size), "portal B chain below its layer")
  local a1 = fake.api.wl_get_object_below("PRJ_1", fake.objects["Portal A"])
  local b1 = fake.api.wl_get_object_below("PRJ_1", fake.objects["Portal B"])
  check(a1 ~= b1, "same names, different objects")
  -- hiding one portal does not hide the other
  portal.set_chain_visible("PRJ_", false, { layer = "Portal A" })
  check(a1.visible == false and b1.visible ~= false, "hide is per layer")
  check(portal.remove_chain("PRJ_", { layer = "Portal A" }) == ra.pool_size + 1, "remove only portal A (pool + image)")
  check(chain_ok(fake, "Portal B", "PRJ_", rb.frame_count, rb.pool_size), "portal B untouched")
  cases.uninstall()
end)

test("task 6: a new UIRenderTarget gets RenderWidth/RenderHeight = screen size at creation", function()
  portal.clear_cache()
  local fake = cases.fake_engine()
  local chain = portal.ensure_chain("RT_", 2, { layer = "Portal UI Layer" })
  check(chain ~= nil, "chain created")
  local img = fake.objects["RT_IMG"]
  check(img and img.int.RenderWidth == VW and img.int.RenderHeight == VH, "screen size written on creation")
  -- an existing render target is not reset on the next call
  img.int.RenderWidth = 777
  portal.clear_cache()
  portal.ensure_chain("RT_", 2, { layer = "Portal UI Layer" })
  check(img.int.RenderWidth == 777, "existing render target keeps its size")
  cases.uninstall()
end)

-- ------------------------------------------------------------ portal crossing geometry
-- main.plane_state fields + main.cross_test. World convention:
-- yaw 0 looks along +x, z is up, distances are cm.

local function portal_rect(cx, cy, cz, hy, hz)
  return { { x = cx, y = cy - hy, z = cz - hz }, { x = cx, y = cy + hy, z = cz - hz },
           { x = cx, y = cy + hy, z = cz + hz }, { x = cx, y = cy - hy, z = cz + hz } }
end
local function cam_x(x, z, yaw, roll)
  return { position = { x = x, y = 0, z = z },
           rotation = { pitch = 0, yaw = yaw or 0, roll = roll or 0 } }
end
local PROJOPT = { type = "perspective", fov_deg = 90 }
local VP = { width = VW, height = VH }

test("crossing: the plane alone fires outside the aperture, cross_test does not", function()
  local pts = portal_rect(500, 0, 0, 100, 100)
  local prev = { x = 460, y = 800, z = 0 }          -- 8 portal widths to the side
  local cam = { position = { x = 540, y = 800, z = 0 }, rotation = { pitch = 0, yaw = 0, roll = 0 } }
  local pl = main.plane_state(pts, cam.position, prev)
  check(pl.crossed == true, "the plane alone fires")
  near(pl.step, 80, 1e-9, "step in cm")
  check(pl.normal ~= nil and math.abs(vector.len3(pl.normal) - 1) < 1e-12, "unit normal reported")
  local x = main.cross_test(pts, cam, prev, PROJOPT, VP)
  check(x.crossed == true, "crossed is still reported for information")
  check(x.inside == false, "the crossing point lies outside the aperture")
  near(x.hit_margin, -700, 1e-9, "the margin is SIGNED: 800 - 100 outside")
  near(x.t, 0.5, 1e-12, "t of the segment crossing")
  check(x.verdict == false, "strict predicate: no teleport")
end)

test("crossing: hit point, clearance, eps, and both directions", function()
  local pts = portal_rect(500, 0, 0, 200, 150)       -- size 500 -> eps 0.5 cm
  local x = main.cross_test(pts, cam_x(600, 0), { x = 400, y = 0, z = 0 }, PROJOPT, VP)
  near(x.t, 0.5, 1e-12, "t")
  near(x.hit.x, 500, 1e-9, "the hit lies on the portal plane")
  near(x.hit.y, 0, 1e-12, "the hit is at the aperture centre")
  near(x.hit_margin, 150, 1e-9, "clearance to the nearest edge (z half-extent)")
  near(x.step, 200, 1e-9, "step")
  near(x.eps, 0.5, 1e-12, "eps = PLANE_EPS * portal size, the float floor is smaller here")
  check(x.inside == true and x.crossed == true, "inside and on definite sides")
  check(x.coverage and x.coverage.covers_viewport == true, "the aperture covers the view 125 cm early")
  check(x.verdict == true, "verdict: forward pass through an aperture big enough to cover")
  -- the same pass seen from the far side, camera turned back to the portal
  local y = main.cross_test(pts, { position = { x = 400, y = 0, z = 0 },
                                  rotation = { pitch = 0, yaw = 180, roll = 0 } },
                                  { x = 600, y = 0, z = 0 }, PROJOPT, VP)
  check(x.front_to_back ~= y.front_to_back, "front_to_back tells the direction of the pass")
  check(y.verdict == true, "the predicate is bidirectional; the CALLER maps direction to teleport")
  near(y.hit_margin, 150, 1e-9, "reverse clearance matches")
end)

test("crossing: a tall narrow strip passes the screen-height heuristic, not the test", function()
  local pts = portal_rect(500, 0, 0, 5, 1000)        -- 10 cm wide, 20 m tall
  local x = main.cross_test(pts, cam_x(540, 0), { x = 460, y = 0, z = 0 }, PROJOPT, VP)
  check(x.inside == true, "the player does pass through the strip")
  check(x.coverage and x.coverage.center_inside == true, "the strip contains the screen centre")
  check(x.coverage.covers_viewport == false, "but it covers none of the sides: no seamless pass")
  check(x.verdict == false, "no teleport")
  check(x.coverage.area_ratio < 0.1, "the covered fraction is small (" ..
    string.format("%.4f", x.coverage.area_ratio) .. ")")
end)

test("crossing: roll does not break the coverage test", function()
  local pts = portal_rect(500, 0, 0, 1000, 1000)
  local x = main.cross_test(pts, cam_x(540, 0, 0, 45), { x = 460, y = 0, z = 0 },
    PROJOPT, VP, { cover_back = 0.05 })
  check(x.verdict == true, "the verdict holds at 45 deg roll")
  check(x.coverage.center_inside == true, "a square aperture covers the view at 45 deg roll")
  near(x.coverage.area_ratio, 1, 1e-9, "whole viewport covered")
  near(x.coverage.sample_back, 0.05 * 2828.4271, 0.01, "cover_back scales with the portal size")
end)

test("crossing: crossing while looking away gives no coverage", function()
  local pts = portal_rect(500, 0, 0, 1000, 1000)
  local x = main.cross_test(pts, cam_x(540, 0, 180), { x = 460, y = 0, z = 0 }, PROJOPT, VP)
  check(x.crossed == true and x.inside == true, "the position test still passes")
  check(x.coverage == nil and x.coverage_error == "not_visible",
    "the sample camera is inside the aperture, the aperture is behind it")
  check(x.verdict == false, "no teleport for a player who is not looking at the portal")
end)

test("crossing: the eps floor stops a camera at rest from flapping sides", function()
  -- a 5 cm portal near 1e5 cm: PLANE_EPS gives 0.005 cm, single precision gives 0.01 cm
  local pts = portal_rect(100000, 0, 0, 2, 1.5)
  local a, b = { x = 99999.994, y = 0, z = 0 }, { x = 100000.006, y = 0, z = 0 }
  local st = main.plane_state(pts, b, a)
  near(st.eps, 100000.006 * main.FLOAT_EPS, 1e-12, "eps comes from the float floor")
  check(st.on_plane == true and st.crossed == false, "the jitter is inside the dead zone: no crossing")
  local none = 0
  for k = 1, 20 do
    local p = k % 2 == 0 and a or b
    local q = k % 2 == 0 and b or a
    if main.plane_state(pts, p, q).crossed then none = none + 1 end
  end
  check(none == 0, "20 jittered frames fire nothing (" .. none .. ")")
  main.FLOAT_EPS = 0                       -- disable coordinate scaling
  local before = 0
  for k = 1, 20 do
    local p = k % 2 == 0 and a or b
    local q = k % 2 == 0 and b or a
    if main.plane_state(pts, p, q).crossed then before = before + 1 end
  end
  main.FLOAT_EPS = 1e-7
  check(before == 20, "without the floor every jittered frame fires (" .. before .. ")")
end)

test("crossing: no segment crossing, no camera, no plane", function()
  local pts = portal_rect(500, 0, 0, 200, 150)
  local x = main.cross_test(pts, cam_x(300, 0), { x = 200, y = 0, z = 0 }, PROJOPT, VP)
  check(x ~= nil, "still returns a table (not nil: nil means no plane)")
  check(x.hit == nil and x.coverage == nil and x.verdict == false, "no hit, no coverage, no verdict")
  check(x.crossed == false, "both frames on the same side")
  check(main.plane_state({ { x = 0, y = 0, z = 0 }, { x = 1, y = 0, z = 0 } }, { x = 0, y = 0, z = 0 }, nil) == nil,
    "2 points give no plane")
  check(main.cross_test(pts, { position = nil }, nil, PROJOPT, VP) == nil, "no camera position")
  check(main.plane_state(pts, { x = 0, y = 0, z = 0 }, nil).crossed == false, "no previous position")
end)

test("crossing: a segment that spans a teleport still passes geometry (the caller must gate it)", function()
  local pts = portal_rect(500, 0, 0, 200, 150)
  local x = main.cross_test(pts, cam_x(510, 0), { x = -1500, y = 0, z = 0 }, PROJOPT, VP)
  near(x.step, 2010, 1e-9, "step is reported so a caller can reject the frame")
  check(x.crossed == true and x.inside == true and x.verdict == true,
    "documented risk: geometry alone cannot see that the segment spans a teleport")
end)

-- ------------------------------------------------------------ crossing state in the loop
-- Per-portal crossing state.

local function cross_fake(pts, names)
  local fake = cases.fake_engine()
  local objs = {}
  for k = 1, #pts do
    local o = fake.new("Point", names and names[k] or string.format("point_%03d", k))
    o.pos = pts[k]; objs[k] = o
  end
  fake.api.wl_get_object_position = function(o) return o.pos end
  -- wl_get_camera_rotation gives (roll, pitch, yaw) in (x, y, z) -- verified live
  local cam = { x = 0, y = 0, z = 0, roll = 0, pitch = 0, yaw = 0 }
  fake.api.wl_get_camera_position = function() return { x = cam.x, y = cam.y, z = cam.z } end
  fake.api.wl_get_camera_rotation = function() return { x = cam.roll, y = cam.pitch, z = cam.yaw } end
  return fake, cam, objs
end

local function walker(fake, cam, defaults)
  return function(x, y, yaw, per_call)
    cam.x, cam.y, cam.yaw = x, y or 0, yaw or 0
    local opts = {
      layer = "Portal UI Layer",
      prefix = "PRJ_",
    }
    for src = 1, 2 do
      local extra = src == 1 and defaults or per_call
      if extra then
        for k, v in pairs(extra) do opts[k] = v end
      end
    end
    return portal.update(opts)
  end
end

test("loop: on_cross fires for the aperture, not for the side of the portal", function()
  portal.clear_cache()
  local fake, cam = cross_fake(portal_rect(500, 0, 0, 200, 150))
  local go, fired, plane = walker(fake, cam), 0, 0
  local function count() return { on_cross = function() fired = fired + 1 end,
    on_plane_cross = function() plane = plane + 1 end } end
  local r1 = go(460, 0, 0, count())
  check(r1.cross_fired == false and r1.cross_suppressed == nil, "frame 1 has no previous camera")
  local r2 = go(540, 0, 0, count())
  check(r2.crossed_plane == true and r2.cross_fired == true, "the pass through the aperture fires")
  check(r2.cross_mode == "aperture", "the default requires an aperture hit")
  near(r2.plane_step, 80, 1e-9, "step")
  local r3 = go(560, 0, 0, count())
  check(r3.cross_fired == false, "one pass does not fire again on the next frame")
  -- the same camera now passes the SIDE of the portal: the plane test fires, the loop does not
  go(560, 220, 0, count())  -- move outside the opening before crossing back
  local r4 = go(460, 220, 0, count())
  check(not r4.cross_fired, "the return through the extended plane misses the aperture")
  local r5 = go(540, 220, 0, count())
  check(r5.crossed_plane == true, "the raw plane test fires beside the aperture")
  check(r5.cross_fired == false and r5.cross_suppressed == nil, "not a candidate: nothing suppressed")
  check(r5.code == "not_visible", "a camera past the plane cannot draw it: crossing still decided")
  check(fired == 1 and plane == 3, "one accepted crossing, three plane crossings (" ..
    fired .. "/" .. plane .. ")")
  cases.uninstall()
end)

test("stationary defaults: actual camera, exact stop, early dispatch and reversals", function()
  portal.clear_cache()
  local fake, cam = cross_fake(portal_rect(500, 0, 0, 200, 150))
  local events = ""
  local solve = main.solve
  main.solve = function(...)
    events = events .. "S"
    return solve(...)
  end
  local go = walker(fake, cam, { on_cross = function() events = events .. "C" end })
  go(480)
  local near_plane = go(499.99)
  local stop = go(500)
  local retreat = go(499.99)
  go(500)
  local through = go(500.01)
  local reverse = go(499.99)
  main.solve = solve
  check(near_plane.prediction_frames == 0 and not near_plane.cross_fired, "no lead")
  check(stop.camera_on_plane and not retreat.cross_fired, "touching and retreating stays put")
  check(through.cross_fired and reverse.cross_fired, "both directions work near the plane")
  check(events == "SSSSSCSCS", "one callback before each crossing solve: " .. events)
  for i = 1, 10 do
    check(go(i % 2 == 1 and 501 or 499).cross_fired, "rapid return " .. i)
  end
  cases.uninstall()
end)

test("prediction and viewport coverage remain opt-in", function()
  portal.clear_cache()
  local fake, cam = cross_fake(portal_rect(500, 0, 0, 200, 150))
  local go = walker(fake, cam, { cross_frames = 1 })
  go(460)
  local predicted = go(490)
  check(predicted.cross_fired and predicted.predicted_position.x == 520, "one-frame lead")
  portal.clear_cache()
  go = walker(fake, cam, { cross_mode = "aperture+cover" })
  go(460, 0, 180)
  local away = go(540, 0, 180)
  check(away.crossed_plane and not away.cross_fired, "strict coverage rejects a rear view")
  cases.uninstall()
end)

test("loop: a camera that stalls in the dead zone and pushes through still fires", function()
  portal.clear_cache()
  local fake, cam = cross_fake(portal_rect(500, 0, 0, 200, 150))   -- eps 0.5 cm
  local go, fired = walker(fake, cam, { fixed_plane_sync = false }), 0
  local function cb() return { on_cross = function() fired = fired + 1 end } end
  local r1 = go(480, 0, 0, cb())
  check(r1.camera_on_plane == false, "a definite side is stored")
  local r2 = go(499.7, 0, 0, cb())
  check(r2.camera_on_plane == true and r2.crossed_plane == false, "the frame-pair sign test is blind")
  local r3 = go(501.0, 0, 0, cb())
  check(r3.crossed_plane == false, "and still sees no opposite pair")
  check(r3.cross_candidate == true and r3.cross_fired == true and fired == 1,
    "the stored DEFINITE side catches the push-through")
  check(r3.cross_suppressed == nil, "not suppressed")
  cases.uninstall()
end)

test("loop: fullscreen edges change rendering without invoking callbacks", function()
  portal.clear_cache()
  local fake, cam = cross_fake(portal_rect(500, 0, 0, 2000, 1500))
  local go, enter, exit_edge = walker(fake, cam), 0, 0
  local function cb() return { on_fullscreen = function() enter = enter + 1 end,
    on_fullscreen_exit = function() exit_edge = exit_edge + 1 end } end
  local r1 = go(400, 0, 0, cb())
  check(r1.fills_screen == true and r1.fullscreen_enter == true, "the image starts covering the screen")
  local r2 = go(400, 0, 0, cb())
  check(r2.fullscreen_enter == false and r2.fullscreen_exit == false, "a second covering frame is an edge no more")
  local r3 = go(-4000, 0, 0, cb())
  check(r3.fills_screen == false and r3.fullscreen_exit == true, "the illusion ends at the EXIT edge")
  check(enter == 0 and exit_edge == 0, "fullscreen latch edges do not invoke teleport callbacks")
  cases.uninstall()
end)

test("loop: explicit cooldown holds the reverse pass", function()
  portal.clear_cache()
  local fake, cam = cross_fake(portal_rect(500, 0, 0, 20, 15))    -- 40x30 cm, limit 200 cm
  local go, fired = walker(fake, cam, { cross_cooldown = 1 }), 0
  local function cb() return { on_cross = function() fired = fired + 1 end } end
  go(460, 0, 0, cb())
  local r2 = go(540, 0, 0, cb())
  check(r2.cross_fired == true, "forward pass fires")
  local r3 = go(460, 0, 180, cb())
  check(r3.crossed_plane == true and r3.cross_fired == false and r3.cross_suppressed == "cooldown",
    "the reverse pass is inside the cooldown: the plane callback still saw it")
  check(fired == 1, "one fire so far")
  cases.uninstall()
  portal.clear_cache()
  fake, cam = cross_fake(portal_rect(500, 0, 0, 20, 15))
  go = walker(fake, cam, { cross_cooldown = 0 })
  go(460, 0, 0, cb())
  local s2 = go(540, 0, 0, cb())
  local s3 = go(460, 0, 180, cb())
  check(s2.cross_fired == true and s3.cross_fired == true and fired == 3,
    "cross_cooldown = 0 lets both directions through")
  cases.uninstall()
end)

test("loop: a segment that spans a teleport is refused, a moved portal re-anchors", function()
  portal.clear_cache()
  local pts, fake, cam, objs = portal_rect(500, 0, 0, 20, 15)
  fake, cam, objs = cross_fake(pts)
  local go = walker(fake, cam)
  go(460, 0, 0)
  local r2 = go(1460, 0, 0)                      -- the player jumped 1000 cm
  near(r2.plane_step, 1000, 1e-9, "step")
  check(r2.crossed_plane == true, "the raw test fires across the jump")
  check(r2.cross_fired == false and r2.cross_suppressed == "step_span",
    "the loop refuses a segment that spans a teleport")
  check(go(1540, 0, 0).cross_fired == false, "and no crossing is invented on the next frame either")
  -- now the points move to a new plane, and the caller says so
  for k = 1, #pts do
    local p = portal_rect(1500, 0, 0, 20, 15)[k]
    objs[k].pos = p
  end
  local r5 = go(1460, 0, 0, { portal_moved = true })
  check(r5.cross_suppressed == "portal_moved" and r5.cross_fired == false,
    "the moved frame cannot fire")
  check(r5.plane_step == nil and r5.crossed_plane == false, "the stale camera position was dropped")
  local r6 = go(1510, 0, 0)
  check(r6.cross_fired == true, "the state re-anchored: the new plane is crossed normally")
  cases.uninstall()
end)

test("loop: the storm bound stops the firing", function()
  portal.clear_cache()
  local fake, cam = cross_fake(portal_rect(500, 0, 0, 20, 15))
  local go = walker(fake, cam, { cross_cooldown = 0, cross_limit = 3, cross_window = 90 })
  local accepted, last = 0, nil
  for k = 1, 5 do
    local x, yaw = (k % 2 == 1) and 460 or 540, (k % 2 == 1) and 180 or 0
    last = go(x, 0, yaw)
    if last.cross_fired then accepted = accepted + 1 end
  end
  check(accepted == 3, "three crossings accepted before the bound (" .. accepted .. ")")
  check(last.cross_storm == true and last.cross_fired == false and
    last.cross_suppressed == "storm", "the bound stops the firing and says so")
  cases.uninstall()
end)

test("loop: the crossing state is per portal, and reset_plane drops it", function()
  portal.clear_cache()
  local pa, pb = portal_rect(500, 0, 0, 200, 150), portal_rect(2000, 0, 0, 200, 150)
  local names_a, names_b = {}, {}
  local fake = cases.fake_engine()
  local all = {}
  for k = 1, 4 do
    local oa = fake.new("Point", "a" .. k); oa.pos = pa[k]; all[#all + 1] = oa
    local ob = fake.new("Point", "b" .. k); ob.pos = pb[k]; all[#all + 1] = ob
    names_a[k], names_b[k] = "a" .. k, "b" .. k
  end
  fake.api.wl_get_object_position = function(o) return o.pos end
  local cam = { x = 0, y = 0, z = 0, roll = 0, pitch = 0, yaw = 0 }
  fake.api.wl_get_camera_position = function() return { x = cam.x, y = cam.y, z = cam.z } end
  fake.api.wl_get_camera_rotation = function() return { x = cam.roll, y = cam.pitch, z = cam.yaw } end
  local function frame(x)
    cam.x = x
    local oa = portal.update({ layer = "Portal A", prefix = "PRJ_", point_names = names_a })
    local ob = portal.update({ layer = "Portal B", prefix = "PRJ_", point_names = names_b })
    return oa, ob
  end
  frame(460)
  local ra, rb = frame(540)
  check(ra.cross_fired == true, "portal A fired")
  check(rb.cross_fired == false and rb.crossed_plane == false, "portal B never saw a side change")
  local keys = 0
  for _ in pairs(portal.cross_state) do keys = keys + 1 end
  check(keys == 2, "one state entry per portal (" .. keys .. "), not one for the camera")
  portal.reset_plane("PRJ_", { layer = "Portal A" })
  local r2a = portal.update({ layer = "Portal A", prefix = "PRJ_", point_names = names_a })
  check(r2a.cross_fired == false, "after reset_plane the next frame cannot fire")
  check(chain_ok(fake, "Portal B", "PRJ_", rb.frame_count, rb.pool_size), "portal B untouched")
  cases.uninstall()
end)

-- Fullscreen latch and commit band.
-- 100 cm from the camera with fov 90 and a 1920x1080 viewport, 1 cm of the portal plane is
-- 9.6 px, so a plane-parallel rectangle of half-extents (150, 200) cm centred at y = 200r - 250
-- is clipped by the viewport borders to a width of exactly 200r cm: the coverage measurement
-- becomes the number r. That is how these tests set the ratio to a chosen value.
local function cover_rect(r) return portal_rect(100, 200 * r - 250, 0, 150, 200) end

test("loop: the latch ENTERS at 0.999 and EXITS at 0.995, so the coverage dip does not flicker", function()
  portal.clear_cache()
  local fake, cam, objs = cross_fake(cover_rect(1.0002))
  local go, enter, exit_edge = walker(fake, cam), 0, 0
  local function cb()
    return { on_fullscreen = function() enter = enter + 1 end,
      on_fullscreen_exit = function() exit_edge = exit_edge + 1 end }
  end
  local function frame(r)
    local pts = cover_rect(r)
    for k = 1, 4 do objs[k].pos = pts[k] end
    return go(0, 0, 0, cb())
  end
  local r1 = frame(1.0002)
  check(r1.status == "ok", "covering frame solves: " .. tostring(r1.code))
  near(r1.cover_ratio, 1, 1e-9, "clipped to the viewport: ratio 1")
  check(r1.fullscreen_enter == true and r1.fullscreen_committed == true, "the ENTER edge")
  local r2 = frame(0.997)
  check(r2.fills_screen == false, "the 1e-6 boolean says it is NOT covering")
  near(r2.cover_ratio, 0.997, 1e-9, "measured ratio")
  check(r2.fullscreen_exit == false and r2.fullscreen_committed == true,
    "the latch holds: 0.997 is above the EXIT threshold")
  local r3 = frame(0.99)
  near(r3.cover_ratio, 0.99, 1e-9, "measured ratio")
  check(r3.fullscreen_exit == true and r3.fullscreen_committed == false, "below 0.995: the EXIT edge")
  local r4 = frame(0.998)
  near(r4.cover_ratio, 0.998, 1e-9, "measured ratio")
  check(r4.fullscreen_enter == false and r4.fullscreen_committed == false,
    "between the two thresholds nothing re-enters: this is the band")
  local r5 = frame(0.9995)
  near(r5.cover_ratio, 0.9995, 1e-9, "measured ratio")
  check(r5.fullscreen_enter == true, "0.9995 crosses ENTER")
    check(enter == 0 and exit_edge == 0,
    "fullscreen latch edges do not invoke teleport callbacks")
  cases.uninstall()
end)

test("loop: COMMIT holds every pool box at identity; uncommit writes the solved shape", function()
  portal.clear_cache()
  local fake, cam, objs = cross_fake(cover_rect(1.0002))
  local go = walker(fake, cam)
  local r1 = go(0, 0, 0)
  check(r1.fullscreen_enter == true, "committed on frame 1")
  check(r1.committed_boxes == r1.pool_size, "every box at identity (" ..
    tostring(r1.committed_boxes) .. "/" .. tostring(r1.pool_size) .. ")")
  local function identity(i)
    local o = fake.objects["PRJ_" .. i]
    if not (o and o.float) then return false end
    for j = 1, #frame_solver.PARAM_NAMES do
      local nm = frame_solver.PARAM_NAMES[j]
      if o.float[nm] ~= portal.IDENTITY_PARAMS[nm] then return false end
    end
    return true
  end
  check(identity(1) and identity(r1.pool_size), "the used box and the deepest spare alike")
  local img = fake.objects["PRJ_IMG"]
  check(img.float.XScale == 1 and img.float.RotationOffset == 0,
    "the render target is at identity too, so the image fills the viewport")
  -- a shape that is NOT the viewport rect: the frame is measured, and NOT drawn
  local pts = cover_rect(0.9995)
  for k = 1, 4 do objs[k].pos = pts[k] end
  local r2 = go(0, 0, 0)
  check(r2.fullscreen_committed == true and r2.fullscreen_exit == false, "still committed")
  check(r2.frames and r2.frames[1] and math.abs(r2.frames[1].params.XScale - 1) > 1e-4,
    "the solve asks for a box that is NOT identity")
  check(identity(1), "and the box stays identity anyway: the commit band writes no shape")
  check(portal.uncommit("PRJ_", { layer = "Portal UI Layer" }) == true, "the caller opens the latch")
  local r3 = go(0, 0, 0)
  check(r3.fullscreen_enter == false and r3.fullscreen_committed == false,
    "the uncommit frame writes the real shape instead of re-entering")
  near(fake.objects["PRJ_1"].float.XScale, r3.frames[1].params.XScale, 1e-6,
    "the solved shape is written back")
  check(r3.committed_boxes == nil, "nothing committed on that frame")
  local r4 = go(0, 0, 0)
  check(r4.fullscreen_enter == true and r4.committed_boxes == r4.pool_size,
    "and the next covering frame commits again, firing ENTER once more")
  cases.uninstall()
end)

test("loop: a COMMITTED chain is not hidden by a frame the solver cannot draw", function()
  portal.clear_cache()
  local fake, cam = cross_fake(portal_rect(500, 0, 0, 200, 150))
  local go = walker(fake, cam)
  local r1 = go(400, 0, 0)
  check(r1.fullscreen_enter == true and r1.committed_boxes == r1.pool_size,
    "the portal covers the screen from 100 cm in front")
  local r2 = go(2500, 0, 0)
  check(r2.code == "not_visible" and r2.behind == true, "every point is behind: no coverage measured")
  check(r2.hidden == nil and r2.fullscreen_committed == true,
    "the illusion is NOT ended, and the chain is NOT hidden")
  check(r2.committed_boxes == r1.pool_size, "identity is written again instead")
  check(r2.cross_suppressed == "step_span", "and that jump is not read as a crossing")
  check(fake.objects["PRJ_1"].visible ~= false, "the chain is still on screen")
  cases.uninstall()
end)

-- Two portals can cover the same screen. Measure both
-- before anything is drawn. The rects below are exactly the frustum size at their own depth, so
-- each covers the whole viewport: the only difference between two of them is depth.
local function frustum_rect(d) return portal_rect(d, 0, 0, d, d * VH / VW) end
local function place(fake, names, pts)
  for k = 1, #pts do fake.objects[names[k]].pos = pts[k] end
end
local PA, PB, UI = { "pA1", "pA2", "pA3", "pA4" }, { "pB1", "pB2", "pB3", "pB4" },
  { layer = "Portal UI Layer" }
local function popts(prefix, names, extra)
  local o = { prefix = prefix, point_names = names, layer = "Portal UI Layer" }
  for k, v in pairs(extra or {}) do o[k] = v end
  return o
end
local function group(portals, extra)
  local input = { portals = portals }
  for k, v in pairs(extra or {}) do input[k] = v end
  return portal.update_all(input)
end

test("arbitration: the nearer candidate owns the frame and the loser is hidden in the same frame",
function()
  portal.clear_cache()
  local fake, cam = cross_fake(frustum_rect(100), PA)
  for k, p in ipairs(frustum_rect(200)) do local o = fake.new("Point", PB[k]); o.pos = p end
  -- both pools must exist first: a portal that has never drawn has nothing to hide, and the
  -- result says so honestly instead of pretending it hid something
  portal.ensure_chain("PA_", portal.pool_for_points(4), UI)
  portal.ensure_chain("PB_", portal.pool_for_points(4), UI)
  local eA, eB = 0, 0
  local out = group({ popts("PA_", PA, { name = "A", on_fullscreen = function() eA = eA + 1 end }),
                      popts("PB_", PB, { name = "B", on_fullscreen = function() eB = eB + 1 end }) })
  check(out.status == "ok" and out.winner == "A", "the nearer candidate owns the frame")
  near(out.depth, 100, 1e-9, "depth is the distance to the plane, in cm")
  check(out.candidates == 2 and out.ambiguous == false, "both cover, and the gap is far outside the band")
  check(out.hidden_by[1] == "B", "the loser is told to stop drawing this frame")
  local a, b = out.portals[1], out.portals[2]
  check(a.owns_screen == true and a.covers_screen == true, "the winner may draw and fire")
  check(a.fullscreen_enter == true and eA == 0,
    "the winner's latch ENTER is recorded; no fullscreen callback fires")
  check(a.committed_boxes == a.pool_size, "the winner drew the illusion, at identity")
  check(b.owns_screen == false and b.covers_screen == true, "B covers the screen but does not own it")
  check(b.fullscreen_enter == true and eB == 0, "its edge is computed, its callback is not called")
  check(b.committed_boxes == nil, "a loser is hidden, not written: nothing is written for it")
  check(b.hidden == true and b.suppressed_by == "A", "hidden, and it says whose decision it was")
  check(fake.objects["PB_1"].visible == false and fake.objects["PA_1"].visible ~= false,
    "the loser's chain is off screen, the winner's is on")
  cases.uninstall()
end)

test("arbitration: a near tie refuses the teleport and keeps the picture", function()
  portal.clear_cache()
  local fake, cam = cross_fake(frustum_rect(100), PA)
  for k, p in ipairs(frustum_rect(105)) do local o = fake.new("Point", PB[k]); o.pos = p end
  portal.ensure_chain("PA_", portal.pool_for_points(4), UI)
  portal.ensure_chain("PB_", portal.pool_for_points(4), UI)
  local eA, eB = 0, 0
  local A, B = popts("PA_", PA, { name = "A", on_fullscreen = function() eA = eA + 1 end }),
    popts("PB_", PB, { name = "B", on_fullscreen = function() eB = eB + 1 end })
  local out = group({ A, B }, { arbitrate_band = 20 })
  check(out.ambiguous == true, "5 cm apart is inside the band, so nobody can be sure")
  check(out.winner == "A", "the picture is still decided: the nearest one draws")
  check(eA == 0 and eB == 0, "no teleport on an ambiguous frame, for either portal")
  check(out.portals[1].ambiguous_portal == true and out.portals[2].ambiguous_portal == true,
    "both candidates report it")
  check(out.portals[1].fullscreen_enter == true and out.portals[2].fullscreen_enter == true,
    "both edges are computed, so neither latch gets stuck on a refused frame")
  -- B becomes the nearer one, but by less than the band: ownership must not move, or the
  -- picture alternates every frame between two portals that look the same from here
  place(fake, PB, frustum_rect(98))
  out = group({ A, B }, { arbitrate_band = 20 })
  check(out.winner == "A" and out.ambiguous == true, "the challenger is nearer, still inside the band")
  check(eA == 0 and eB == 0, "and still no teleport")
  -- the gap is now 40 cm, outside the band: ownership moves to the nearer portal
  place(fake, PB, frustum_rect(60))
  check(portal.uncommit("PB_", UI) == true, "B's latch is opened, so its next frame writes the real shape")
  out = group({ A, B }, { arbitrate_band = 20 })
  check(out.winner == "B" and out.ambiguous == false, "outside the band, the nearer one takes over")
  near(out.depth, 60, 1e-9, "the new winner's depth")
  check(out.portals[2].owns_screen == true and out.portals[2].committed_boxes == nil,
    "the new owner draws, and the uncommit frame does not re-enter")
  check(out.portals[1].hidden == true and out.portals[1].suppressed_by == "B",
    "the old owner is hidden this frame and says whose decision it was")
  check(eA == 0 and eB == 0, "no callback yet, for either portal")
  out = group({ A, B }, { arbitrate_band = 20 })
  check(out.portals[2].fullscreen_enter == true and eB == 0 and eA == 0,
    "its next covering frame ENTERS; fullscreen edges invoke no callbacks")
  cases.uninstall()
end)

test("arbitration: the portal the player is passing through owns that frame", function()
  portal.clear_cache()
  local fake, cam = cross_fake(frustum_rect(100), PA)
  for k, p in ipairs(frustum_rect(200)) do local o = fake.new("Point", PB[k]); o.pos = p end
  portal.ensure_chain("PA_", portal.pool_for_points(4), UI)
  portal.ensure_chain("PB_", portal.pool_for_points(4), UI)
  local xa, xb = 0, 0
  local A, B = popts("PA_", PA, { name = "A", on_cross = function() xa = xa + 1 end }),
    popts("PB_", PB, { name = "B", on_cross = function() xb = xb + 1 end })
  local out = group({ A, B })
  check(out.winner == "A", "walking towards both, the nearer one owns the picture")
  local pool = out.portals[1].pool_size
  -- the crossing frame: A cannot be measured as covering (the camera is past its plane), B still
  -- covers the whole screen. This is the frame where the wrong image would be shown.
  cam.x = 110
  out = group({ A, B })
  check(out.candidates == 1 and out.winner == "A", "the crossing portal takes the frame, not the covering one")
  check(xa == 1 and xb == 0, "the pass through A fires; B does not answer for it")
  check(out.portals[1].cross_fired == true and out.portals[1].code == "not_visible",
    "the solve still cannot draw A on that frame")
  check(out.portals[1].behind == true and out.portals[1].hidden == nil,
    "A's illusion is not ended: its committed chain keeps drawing")
  check(out.portals[1].committed_boxes == pool, "identity is written again (" ..
    tostring(out.portals[1].committed_boxes) .. "/" .. tostring(pool) .. ")")
  check(out.portals[2].suppressed_by == "A" and out.portals[2].hidden == true,
    "B is hidden, so the picture comes from the portal being passed through")
  check(out.hidden_by[1] == "B", "and the summary names it")
  cases.uninstall()
end)

test("arbitration: a portal behind the camera can never win, and a window is not a candidate",
function()
  portal.clear_cache()
  local fake, cam = cross_fake(frustum_rect(100), PA)
  -- B is a small window 300 cm away: it covers nothing, so it draws its own shape
  for k, p in ipairs(portal_rect(300, 0, 0, 20, 15)) do
    local o = fake.new("Point", PB[k]); o.pos = p
  end
  portal.ensure_chain("PA_", portal.pool_for_points(4), UI)
  portal.ensure_chain("PB_", portal.pool_for_points(4), UI)
  local eB = 0
  local A, B = popts("PA_", PA, { name = "A" }),
    popts("PB_", PB, { name = "B", on_fullscreen = function() eB = eB + 1 end })
  local out = group({ A, B })
  check(out.candidates == 1 and out.winner == "A", "only a portal that covers the screen can conflict")
  check(out.portals[2].covers_screen == false and out.portals[2].owns_screen == true,
    "the window stays active: it is not hidden")
  check(out.portals[2].hidden == nil and out.portals[2].frames and out.portals[2].frames[1],
    "and it gets the shape it solved")
  -- now B covers the screen too, but from behind the eye: its |distance| is the smaller one,
  -- so a depth rule alone would have given it the frame
  place(fake, PB, portal_rect(-50, 0, 0, 200, 112.5))
  out = group({ A, B })
  check(out.candidates == 1 and out.winner == "A", "a portal behind the camera is not a candidate")
  check(out.portals[2].code == "not_visible" and out.portals[2].behind == true,
    "every point of it is behind the view")
  check(out.portals[2].hidden == true and out.portals[2].suppressed_by == nil,
    "it is hidden by its own behind-the-view path, not by arbitration: it was never a candidate")
  -- arbitrate = false keeps the old behaviour: nothing is hidden, so the drawing order decides
  place(fake, PB, frustum_rect(300))
  out = group({ A, B }, { arbitrate = false })
  check(out.winner == nil and out.hidden_by[1] == nil, "no ownership decision, nothing hidden")
  check(eB == 0 and out.portals[2].hidden == nil,
    "the window remains visible; fullscreen latch edges invoke no callbacks")
  cases.uninstall()
end)

test("arbitration: a player teleport re-anchors every portal of the group", function()
  portal.clear_cache()
  local fake, cam = cross_fake(frustum_rect(100), PA)
  for k, p in ipairs(frustum_rect(200)) do local o = fake.new("Point", PB[k]); o.pos = p end
  local xa, xb = 0, 0
  local A, B = popts("PA_", PA, { name = "A", on_cross = function() xa = xa + 1 end }),
    popts("PB_", PB, { name = "B", on_cross = function() xb = xb + 1 end })
  group({ A, B }, { cross_frames = 0 })  -- frame 1: anchor without prediction
  cam.x = 1000                           -- frame 2: the player teleports 1000 cm ahead
  local out = group({ A, B }, { cross_frames = 0 })
  check(out.portals[2].cross_fired == true, "B's default limit (4 x its size) accepts a 1000 cm segment")
  check(out.portals[1].cross_suppressed == "step_span", "A's smaller aperture rejects the same segment")
  check(xa == 0 and xb == 1, "one teleport, and a crossing answered for it")
  portal.clear_cache(); xa, xb = 0, 0
  cam.x = 0
  group({ A, B }, { cross_frames = 0 })
  cam.x = 1000
  out = group({ A, B }, { cross_frames = 0, reanchor = true })
  check(xa == 0 and xb == 0, "with reanchor nothing fires: no portal answers from before the jump")
  check(out.portals[1].cross_suppressed == "reanchor" and out.portals[2].cross_suppressed == "reanchor",
    "and the gate applies to every portal, not only to the one being passed through")
  check(out.portals[1].crossed_plane == false and out.portals[2].crossed_plane == false,
    "with no stored position there is no segment to test, so the plane reports no crossing")
  cases.uninstall()
end)

test("arbitration: the camera is read once for the whole group, not per portal", function()
  portal.clear_cache()
  local fake, cam = cross_fake(frustum_rect(100), PA)
  for k, p in ipairs(frustum_rect(200)) do local o = fake.new("Point", PB[k]); o.pos = p end
  for k, p in ipairs(frustum_rect(300)) do local o = fake.new("Point", "pC" .. k); o.pos = p end
  local cams = 0
  fake.api.wl_get_camera_position = function() cams = cams + 1; return { x = cam.x, y = cam.y, z = cam.z } end
  local out = group({ popts("PA_", PA, { name = "A" }), popts("PB_", PB, { name = "B" }),
    popts("PC_", { "pC1", "pC2", "pC3", "pC4" }, { name = "C" }) }, { viewport = VP })
  check(cams == 1, "one camera read for three portals (" .. cams .. ")")
  check(out.viewport == VP, "the viewport given to the group is the one the pass uses")
  check(out.portals[2].point_names and #out.portals[2].point_names == 4, "each portal keeps its own points")
  check(out.candidates == 3 and out.winner == "A", "three candidates, the nearest one wins")
  check(#out.hidden_by == 2, "the other two are hidden in the same frame")
  cases.uninstall()
end)

test("arbitration: crossing owner is independent of portal list order", function()
  local function run(reverse)
    portal.clear_cache()
    local near_pts = portal_rect(500, 0, 0, 200, 150)
    local far_pts = portal_rect(800, 0, 0, 200, 150)
    local fake, cam = cross_fake(near_pts, PA)

    for k, p in ipairs(far_pts) do
      local o = fake.new("Point", PB[k])
      o.pos = p
    end

    local A = popts("PA_", PA, {
      name = "A",
      cross_mode = "aperture",
      cross_frames = 0,
      max_step = false,
    })
    local B = popts("PB_", PB, {
      name = "B",
      cross_mode = "aperture",
      cross_frames = 0,
      max_step = false,
    })

    local first, second = A, B
    if reverse then first, second = B, A end

    local out1 = group({ first, second })
    cam.x = 900
    local out2 = group({ first, second })

    local fired = {}
    for i = 1, #out2.portals do
      local r = out2.portals[i]
      if r.cross_fired then fired[#fired + 1] = r end
    end

    cases.uninstall()
    check(#fired <= 1, "at most one crossing fires")
    return out2.winner
  end

  local winner_ab = run(false)
  local winner_ba = run(true)
  check(winner_ab == winner_ba,
    "crossing ownership does not depend on portal list order")
end)


-- ------------------------------------------------------------ section I: the reverse band
-- after a crossing has teleported the player, standing at the boundary jitters: the next
-- frame reads the camera a few cm past the plane, the frame after that reads it back on the far
-- side of the plane, and a fresh crossing fires for it. The band is the caller's lever: a
-- crossing BACK is refused until the camera has been cross_band cm deep on the side it was sent
-- to. It is a distance in cm because for a portal that follows the player that depth is a
-- fixed number only the caller knows.

test("crossing: the reverse band refuses the crossing back until the walk earns it", function()
  portal.clear_cache()
  local fake, cam = cross_fake(portal_rect(500, 0, 0, 200, 150), PA)
  portal.ensure_chain("PA_", portal.pool_for_points(4), UI)
  local fired = 0
  local o = popts("PA_", PA, { cross_mode = "aperture", cross_band = 50, cross_cooldown = 0,
    cross_frames = 0,
    on_cross = function() fired = fired + 1 end })
  cam.x = 460
  portal.update(o)                     -- frame 1: nothing stored yet, nothing can cross
  cam.x = 540
  local r = portal.update(o)           -- frame 2: 40 cm past the plane, the crossing fires
  check(r.cross_fired == true and fired == 1, "the forward crossing fires")
  local fwd = r.cross_front_to_back
  cam.x = 505
  r = portal.update(o)                 -- frame 3: still on the far side, 5 cm past the plane
  check(r.cross_candidate == false and r.cross_suppressed == nil,
    "no candidate, so nothing reports a refusal: the band label needs a crossing on the table")
  cam.x = 495
  r = portal.update(o)                 -- frame 4: shuffled back through the plane
  check(r.cross_candidate == true and r.cross_fired == false and fired == 1,
    "the crossing back is a candidate, and the band keeps it from firing")
  check(r.cross_suppressed == "cross_band", "refused by the band, not by the cooldown or the step")
  near(r.cross_reach, 40, 1e-9, "the result says how deep the camera got on that side: 40 cm")
  check(r.cross_front_to_back ~= fwd, "the direction of the pass is reported")
  cam.x = 560
  r = portal.update(o)                 -- frame 5: back through the plane, forward again
  check(r.cross_fired == true and fired == 2, "the band does not block the forward direction")
  cam.x = 480
  r = portal.update(o)                 -- frame 6: coming back from 60 cm deep
  check(r.cross_fired == true and fired == 3, "a walk deeper than the band earns the crossing back")
  check(r.cross_suppressed == nil, "and nothing reports a suppression on that frame")
  cases.uninstall()
end)

test("crossing: with no cross_band the crossing back fires, and the jitter ends as a storm", function()
  portal.clear_cache()
  local fake, cam = cross_fake(portal_rect(500, 0, 0, 200, 150), PA)
  portal.ensure_chain("PA_", portal.pool_for_points(4), UI)
  local fired, storm = 0, false
  local o = popts("PA_", PA, { cross_mode = "aperture", cross_cooldown = 0,
    cross_window = 90, cross_limit = 5,
    on_cross = function() fired = fired + 1 end })
  cam.x = 460
  portal.update(o)
  cam.x = 540
  local r = portal.update(o)
  check(r.cross_fired == true, "the forward crossing fires")
  cam.x = 495
  r = portal.update(o)
  check(r.cross_fired == true and fired == 2, "5 cm past the plane: the crossing back fires anyway")
  check(r.cross_suppressed == nil, "cross_band = 0 is the default: the rule is off, the old behaviour")
  -- the same jitter left unbounded is exactly what the configured storm bound catches, so the
  -- result says so instead of firing forever
  for i = 1, 12 do
    cam.x = (i % 2 == 0) and 540 or 460
    r = portal.update(o)
    if r.cross_storm == true then storm = true end
  end
  check(storm, "a boundary jitter with the band off ends as cross_storm, not as endless teleports")
  check(fired <= 6, "and at most cross_limit + the two fires above (" .. fired .. ")")
  cases.uninstall()
end)

-- ------------------------------------------------------------ the portal travels
-- Apply the offset only after an accepted crossing.

test("portal travel: an accepted crossing moves every point prop and re-anchors the state", function()
  portal.clear_cache()
  local fake, cam = cross_fake(portal_rect(500, 0, 0, 20, 15), PA)
  portal.ensure_chain("PA_", portal.pool_for_points(4), UI)
  local fired = 0
  local o = popts("PA_", PA, { cross_mode = "aperture", cross_cooldown = 0,
    portal_offset = { x = 100, y = 0, z = 0 }, on_cross = function() fired = fired + 1 end })
  cam.x = 460
  local r = portal.update(o)
  check(r.portal_move == nil, "no crossing, so the portal stays where it is")
  cam.x = 540
  r = portal.update(o)
  check(r.cross_fired == true and fired == 1, "the crossing is accepted")
  check(r.portal_move ~= nil and r.portal_move.points == 4 and r.portal_move.verified == true,
    "four props asked, four props read back")
  near(r.portal_move.max_error, 0, 1e-12, "the fake engine gave the exact positions back")
  near(r.portal_move.offset.x, 100, 1e-12, "the applied offset is reported as it was applied")
  for k = 1, 4 do near(fake.objects[PA[k]].pos.x, 600, 1e-12, "point " .. k .. " is on the new plane") end
  cam.x = 560
  r = portal.update(o)
  check(r.plane_step == nil and r.crossed_plane == false and r.cross_fired == false,
    "the frame after a move cannot fire: the seam re-anchored its own state")
  near(math.abs(r.plane_distance), 40, 1e-9, "and the plane is measured where the props now are")
  cam.x = 640
  r = portal.update(o)
  check(r.cross_fired == true and fired == 2 and r.portal_move.points == 4,
    "a real step across the moved plane is a crossing like any other, and the portal travels again")
  near(fake.objects[PA[1]].pos.x, 700, 1e-12, "the portal keeps walking with the player")
  cases.uninstall()
end)

test("portal travel: the frame that travels is drawn from the plane the player passed through", function()
  portal.clear_cache()
  -- a rect lying ALONG the view axis, so the frame that crosses its plane still has points in
  -- front of the camera: a portal head-on is always behind the camera on its own crossing frame.
  local pts = { { x = 400, y = 0, z = -150 }, { x = 900, y = 0, z = -150 },
                { x = 900, y = 0, z = 150 }, { x = 400, y = 0, z = 150 } }
  local fake, cam = cross_fake(pts, PA)
  portal.ensure_chain("PA_", portal.pool_for_points(4), UI)
  local moving = popts("PA_", PA, { cross_mode = "aperture", cross_cooldown = 0,
    portal_offset = { x = 0, y = 100, z = 0 } })
  cam.x, cam.y = 600, -10
  portal.update(moving)
  cam.y = 10
  local crossed = portal.update(moving)
  check(crossed.status == "ok" and crossed.cross_fired == true, "the crossing frame is drawable (" ..
    tostring(crossed.code) .. ")")
  local a = crossed.frames[1].params
  check(fake.objects[PA[1]].pos.y == 100, "and the props moved by the offset after the solve")
  -- the props are at y = 100 now; put them back and run the same two frames with the travel
  -- switched off. Same camera path, same aperture, so the written shape must be identical: the
  -- move happens after the solve, never instead of it.
  place(fake, PA, pts)
  local still = popts("PA_", PA, { cross_mode = "aperture", cross_cooldown = 0,
    portal_offset = { x = 0, y = 100, z = 0 }, move_portal = false })
  cam.y = -10
  portal.update(still)
  cam.y = 10
  crossed = portal.update(still)
  check(crossed.cross_fired == true and crossed.portal_move == nil,
    "the teleport fires and the portal does not travel (the one-end portal)")
  for k = 1, 4 do
    near(fake.objects[PA[k]].pos.y, 0, 1e-12, "point " .. k .. " stayed at the plane you passed through")
  end
  local b = crossed.frames[1].params
  near(a.XScale, b.XScale, 1e-12, "a portal that travels draws the shape it would have drawn")
  near(a.XPositionOffset, b.XPositionOffset, 1e-12, "and in the same place on the screen")
  cam.y = 5
  local r = portal.update(still)
  check(r.plane_step ~= nil, "without the move the state keeps its segment: 5 cm of step is measured")
  cases.uninstall()
end)

test("portal travel: only the portal whose crossing fired moves, even on a frame the solver cannot draw", function()
  portal.clear_cache()
  local fake, cam = cross_fake(frustum_rect(100), PA)
  for k, p in ipairs(frustum_rect(200)) do local o = fake.new("Point", PB[k]); o.pos = p end
  portal.ensure_chain("PA_", portal.pool_for_points(4), UI)
  portal.ensure_chain("PB_", portal.pool_for_points(4), UI)
  local A, B = popts("PA_", PA, { name = "A" }), popts("PB_", PB, { name = "B" })
  group({ A, B })                      -- frame 1: both anchor; the offset comes from the group
  cam.x = 110
  local out = group({ A, B }, { portal_offset = { x = 1200, y = 0, z = 0 } })
  check(out.winner == "A" and out.portals[1].cross_fired == true, "A is the portal being passed through")
  check(out.portals[1].code == "not_visible" and out.portals[1].portal_move ~= nil,
    "the solve cannot draw that frame, and the portal travels anyway: a teleport is not a draw")
  check(out.moved ~= nil and #out.moved == 1 and out.moved[1] == "A", "the summary names who travelled")
  for k = 1, 4 do
    near(fake.objects[PA[k]].pos.x, 1300, 1e-9, "A moved by the offset given at the group level")
    near(fake.objects[PB[k]].pos.x, 200, 1e-9, "B lost the frame, so it did not move")
  end
  check(out.portals[2].portal_move == nil and out.portals[2].suppressed_by == "A",
    "the loser reports no move and says who took the picture")
  cases.uninstall()
end)

test("portal travel: the write is verified, and an engine that ignores it is reported, not assumed", function()
  portal.clear_cache()
  local fake, cam = cross_fake(portal_rect(500, 0, 0, 20, 15), PA)
  portal.ensure_chain("PA_", portal.pool_for_points(4), UI)
  local asked = {}
  fake.api.wl_set_object_position = function(o, x, y, z) asked[o.name] = { x = x, y = y, z = z } end
  local o = popts("PA_", PA, { cross_mode = "aperture", cross_cooldown = 0,
    portal_offset = { x = 100, y = 0, z = 0 } })
  cam.x = 460
  portal.update(o)
  cam.x = 540
  local r = portal.update(o)
  check(r.cross_fired == true and r.portal_move ~= nil, "the crossing fired, so the move was asked for")
  check(r.portal_move.verified == false, "the read-back disagrees: the props are where they were")
  near(r.portal_move.max_error, 100, 1e-9, "the result says by how much, in cm")
  near(fake.objects[PA[1]].pos.x, 500, 1e-12, "nothing actually moved in the engine")
  check(asked[PA[1]] ~= nil and math.abs(asked[PA[1]].x - 600) < 1e-12, "the write was still issued for every point")
  check(r.portal_reanchored == true, "the state reanchors anyway: the seam cannot undo a partial move")
  -- the frame after a move has no segment, so earn a second crossing the same way as before:
  -- anchor, then cross. This time with verify = false, which must not pretend a check happened.
  cam.x = 460
  portal.update(o)
  o.verify = false
  cam.x = 540
  r = portal.update(o)
  check(r.cross_fired == true and r.portal_move ~= nil and r.portal_move.points == 4,
    "the move was asked for again, four props")
  check(r.portal_move.verified == nil and r.portal_move.max_error == nil and
    r.portal_move.checked == false, "verify = false: nothing read back, so nothing claimed")
  cases.uninstall()
end)

test("portal travel: the vector is the one the frame was called with, so a caller can flip it inside on_cross", function()
  portal.clear_cache()
  local fake, cam = cross_fake(portal_rect(500, 0, 0, 20, 15), PA)
  portal.ensure_chain("PA_", portal.pool_for_points(4), UI)
  local off = { x = 100, y = 0, z = 0 }
  local o = popts("PA_", PA, { cross_mode = "aperture", cross_cooldown = 0, portal_offset = off,
    on_cross = function() off.x, off.y, off.z = -off.x, -off.y, -off.z end })
  cam.x = 460
  portal.update(o)
  cam.x = 540
  local r = portal.update(o)
  check(r.cross_fired == true and r.portal_move ~= nil and r.portal_move.offset.x == 100,
    "the callback negated the caller's table, and THIS frame still applied +100")
  near(fake.objects[PA[1]].pos.x, 600, 1e-12, "the props went the way the frame was called, not back")
  cam.x = 620
  portal.update(o)                     -- the frame after a move has no segment: it re-anchors
  cam.x = 580
  r = portal.update(o)                 -- and walking back through the moved plane earns the crossing
  check(r.cross_fired == true and r.portal_move.offset.x == -100, "the negation took effect on this frame")
  for k = 1, 4 do
    near(fake.objects[PA[k]].pos.x, 500, 1e-12, "the round trip puts every point back where it started")
  end
  cam.x = 520
  r = portal.update(o)
  check(r.portal_move_error == nil, "a valid offset reports nothing but the move itself")
  cases.uninstall()
end)

test("portal travel: an offset that is not a vector is reported on every frame, not only when it fires", function()
  portal.clear_cache()
  local fake, cam = cross_fake(portal_rect(500, 0, 0, 20, 15), PA)
  portal.ensure_chain("PA_", portal.pool_for_points(4), UI)
  local o = popts("PA_", PA, { cross_mode = "aperture", cross_cooldown = 0, portal_offset = { x = 100 } })
  cam.x = 460
  local r = portal.update(o)
  check(r.cross_fired == false and r.portal_move_error == "invalid_offset",
    "a frame that does not even cross still says the configuration is broken")
  cam.x = 540
  r = portal.update(o)
  check(r.cross_fired == true and r.portal_move_error == "invalid_offset" and r.portal_move == nil,
    "the crossing is accepted as before, and the move is refused before a single prop is touched")
  near(fake.objects[PA[1]].pos.x, 500, 1e-12, "and the points are exactly where they were")
  cam.x = 520
  r = portal.update(o)
  check(r.plane_step ~= nil, "the state is not re-anchored, because nothing moved")
  cases.uninstall()
end)

-- ------------------------------------------------------------ report
print(string.format("\npassed %d, failed %d", passed, failed))
for i = 1, #failures do print("  FAIL " .. failures[i]) end
if failed > 0 then os.exit(1) end
