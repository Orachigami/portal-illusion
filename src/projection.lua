-- projection.lua : 3D rectangle -> clipped screen polygon.
--
-- Pipeline (no division before clipping):
--   world point --(camera basis)--> view (x right, y up, z forward/depth)
--   view --(projection)--> homogeneous clip space (X, Y, Z, W)
--   Sutherland-Hodgman against -W<=X<=W, -W<=Y<=W, Z>=-W (near), Z<=W (far, optional)
--   perspective division X/W, Y/W  (W >= near > 0 is guaranteed by the near plane)
--   NDC -> screen pixels: sx = (ndx+1)/2*vw, sy = (1-ndy)/2*vh (origin top-left, y down)
--
-- World axes follow Unreal Engine: X forward, Y right, Z up (left-handed).

local vector = require("vector")
local polygon = require("polygon")
local polygon_clip = require("polygon_clip")

local sin, cos, tan, rad, abs = math.sin, math.cos, math.tan, math.rad, math.abs
local is_finite = vector.is_finite

local projection = {}

projection.PLANARITY_TOL = 1e-3   -- relative to the quad size
projection.SNAP_EPS = 1e-7        -- px, removes rounding noise at the viewport border
projection.MIN_WIDTH_PX = 0.25    -- px, thinner polygons are treated as degenerate (edge-on)
-- Default near plane for perspective. The portal is a UI cut-out, not geometry
-- clipped by the renderer, so the visible part is everything in front of the
-- eye (depth > 0). A near plane of 10 cm cut away most of the portal when the
-- camera was a few cm from the portal plane (TASKS 2026-12-04 #1). A tiny
-- positive near keeps the division safe and changes nothing measurable.
projection.DEFAULT_NEAR = 0.01
projection.MAX_POINTS = 64

local function err(code, message) return nil, { code = code, message = message } end

-- ------------------------------------------------------------------ camera

-- camera = { position = {x,y,z}, rotation = {pitch=, yaw=, roll=} (degrees) }
--      or  { position = ..., forward = {x,y,z}, up = {x,y,z} (optional, default +Z) }
-- Returns { pos, f (forward), r (right), u (up) } or nil, err.
function projection.camera_basis(camera)
  if type(camera) ~= "table" then return err("invalid_camera", "camera must be a table") end
  local pos = vector.to3(camera.position)
  if not pos then return err("invalid_camera", "camera.position is missing or not finite") end

  local f, r, u
  if camera.forward then
    f = vector.to3(camera.forward)
    f = f and vector.norm3(f)
    if not f then return err("invalid_camera", "camera.forward is zero or not finite") end
    local up = camera.up and vector.to3(camera.up) or { x = 0, y = 0, z = 1 }
    if not up then return err("invalid_camera", "camera.up is not finite") end
    r = vector.norm3(vector.cross3(up, f))
    if not r then return err("invalid_camera", "camera.up is parallel to camera.forward") end
    u = vector.cross3(f, r)
  elseif camera.rotation then
    local rot = camera.rotation
    local p, y, rl = rot.pitch or 0, rot.yaw or 0, rot.roll or 0
    if not (is_finite(p) and is_finite(y) and is_finite(rl)) then
      return err("invalid_camera", "camera.rotation is not finite")
    end
    p, y, rl = rad(p), rad(y), rad(rl)
    f = { x = cos(p) * cos(y), y = cos(p) * sin(y), z = sin(p) }
    local r0 = { x = -sin(y), y = cos(y), z = 0 }
    local u0 = vector.cross3(f, r0)
    u = vector.add3(vector.scale3(u0, cos(rl)), vector.scale3(r0, sin(rl)))
    r = vector.sub3(vector.scale3(r0, cos(rl)), vector.scale3(u0, sin(rl)))
  else
    return err("invalid_camera", "camera needs rotation or forward")
  end
  return { pos = pos, f = f, r = r, u = u }
end

-- world point -> view point (x right, y up, z = depth), cm.
-- Params: basis = projection.camera_basis result; p = world point {x,y,z}.
function projection.to_view(basis, p)
  local d = vector.sub3(p, basis.pos)
  return { x = vector.dot3(d, basis.r), y = vector.dot3(d, basis.u), z = vector.dot3(d, basis.f) }
end

-- --------------------------------------------------------------- projection

-- proj = { type = "perspective", fov_deg = 90 (horizontal), fov_y_deg = nil, near = 0.01, far = nil }
--     or { type = "orthographic", width = <world units across the viewport>, height = nil,
--          near = 0, far = nil }
-- viewport = { width = px, height = px }
-- Returns the projection parameters P = { kind, vw, vh, kx, ky, near, far }
--      or nil, { code, message }.
function projection.build(proj, viewport)
  if type(viewport) ~= "table" or not is_finite(viewport.width) or not is_finite(viewport.height)
    or viewport.width <= 0 or viewport.height <= 0 then
    return err("invalid_viewport", "viewport width and height must be finite and > 0")
  end
  proj = proj or {}
  local kind = proj.type or "perspective"
  local vw, vh = viewport.width, viewport.height
  local P = { kind = kind, vw = vw, vh = vh, far = proj.far }

  if kind == "perspective" then
    local fov = proj.fov_deg or 90
    if not is_finite(fov) or fov <= 0 or fov >= 179.9 then
      return err("invalid_camera", "fov_deg must be in (0, 179.9)")
    end
    P.kx = 1 / tan(rad(fov) / 2)
    if proj.fov_y_deg ~= nil then
      local fy = proj.fov_y_deg
      if not is_finite(fy) or fy <= 0 or fy >= 179.9 then
        return err("invalid_camera", "fov_y_deg must be in (0, 179.9)")
      end
      P.ky = 1 / tan(rad(fy) / 2)
    else
      P.ky = P.kx * vw / vh
    end
    P.near = proj.near or projection.DEFAULT_NEAR
    if not is_finite(P.near) or P.near <= 0 then
      return err("invalid_camera", "perspective near must be finite and > 0")
    end
  elseif kind == "orthographic" then
    local w = proj.width
    if not is_finite(w) or w <= 0 then
      return err("invalid_camera", "orthographic width must be finite and > 0")
    end
    local h = proj.height or (w * vh / vw)
    if not is_finite(h) or h <= 0 then
      return err("invalid_camera", "orthographic height must be finite and > 0")
    end
    P.kx, P.ky = 2 / w, 2 / h
    P.near = proj.near or 0
    if not is_finite(P.near) then return err("invalid_camera", "near must be finite") end
  else
    return err("invalid_camera", "unknown projection type '" .. tostring(kind) .. "'")
  end

  if P.far ~= nil and (not is_finite(P.far) or P.far <= P.near) then
    return err("invalid_camera", "far must be finite and > near")
  end
  return P
end

-- view point -> homogeneous clip point {x,y,z,w}
function projection.to_clip(P, v)
  local n, f = P.near, P.far
  if P.kind == "perspective" then
    local z
    if f then z = (v.z * (f + n) - 2 * f * n) / (f - n) else z = v.z - 2 * n end
    return { x = v.x * P.kx, y = v.y * P.ky, z = z, w = v.z }
  end
  local z
  if f then z = 2 * (v.z - n) / (f - n) - 1 else z = (v.z - n) - 1 end
  return { x = v.x * P.kx, y = v.y * P.ky, z = z, w = 1 }
end

local function snap(v, target)
  if abs(v - target) <= projection.SNAP_EPS then return target end
  return v
end

-- clip point (already inside the volume) -> screen pixel, or nil, err
function projection.clip_to_screen(P, c)
  local wmin = (P.kind == "perspective") and (P.near * 0.5) or 0.5
  if not (c.w >= wmin) then return err("invalid_w", "clip w too small for division") end
  local nx, ny = c.x / c.w, c.y / c.w
  local sx = (nx + 1) * 0.5 * P.vw
  local sy = (1 - ny) * 0.5 * P.vh
  if not (is_finite(sx) and is_finite(sy)) then return err("invalid_numbers", "non-finite screen point") end
  sx = snap(snap(sx, 0), P.vw)
  sy = snap(snap(sy, 0), P.vh)
  return { x = sx, y = sy }
end

-- Single point without clipping (for overlays/tests). nil, err if not in front.
function projection.project_point(p, camera, proj, viewport)
  local basis, e = projection.camera_basis(camera)
  if not basis then return nil, e end
  local P, e2 = projection.build(proj, viewport)
  if not P then return nil, e2 end
  local v3 = vector.to3(p)
  if not v3 then return err("invalid_points", "point not finite") end
  local c = projection.to_clip(P, projection.to_view(basis, v3))
  if P.kind == "perspective" and c.w < P.near then return err("behind_camera", "point is behind the near plane") end
  local nx, ny = c.x / c.w, c.y / c.w
  return { x = (nx + 1) * 0.5 * P.vw, y = (1 - ny) * 0.5 * P.vh, depth = c.w }
end

-- ---------------------------------------------------------- rectangle input

-- Puts 4 (or more) coplanar points into cyclic order around their centroid.
-- Fixes "bow-tie" inputs such as corners given as 1,2,3,4 = TL,TR,BL,BR.
function projection.cyclic_order(points)
  local n = #points
  local c = { x = 0, y = 0, z = 0 }
  for i = 1, n do c = vector.add3(c, points[i]) end
  c = vector.scale3(c, 1 / n)
  -- best-conditioned normal from all pairs
  local best, bl = nil, 0
  for i = 1, n do
    for j = i + 1, n do
      local cr = vector.cross3(vector.sub3(points[i], c), vector.sub3(points[j], c))
      local l = vector.len3(cr)
      if l > bl then best, bl = cr, l end
    end
  end
  if not best then return nil end
  local nrm = vector.norm3(best)
  local u
  for i = 1, n do
    u = vector.norm3(vector.sub3(points[i], c))
    if u then break end
  end
  if not (nrm and u) then return nil end
  local v = vector.cross3(nrm, u)
  local items = {}
  for i = 1, n do
    local d = vector.sub3(points[i], c)
    items[i] = { p = points[i], a = vector.atan2(vector.dot3(d, v), vector.dot3(d, u)), i = i }
  end
  table.sort(items, function(a, b) return a.a < b.a end)
  local out, order = {}, {}
  for i = 1, n do out[i] = items[i].p; order[i] = items[i].i end
  return out, order, nrm, c
end

-- Validates the 3D input: N >= 3 coplanar points forming a convex polygon
-- (any order: they are sorted around their centroid).
-- Returns ordered points, info = { order, normal, centroid, size, count, planarity,
--          is_rectangle, max_corner_cos }
--      or nil, { code, message }.
function projection.validate_points(points)
  if type(points) ~= "table" or #points < 3 then
    return err("invalid_points", "at least 3 points are required")
  end
  local n = #points
  if n > projection.MAX_POINTS then
    return err("invalid_points", "at most " .. projection.MAX_POINTS .. " points are supported")
  end
  local pts = {}
  for i = 1, n do
    local p = vector.to3(points[i])
    if not p then return err("invalid_points", "point " .. i .. " is missing or not finite") end
    pts[i] = p
  end
  local size = 0
  for i = 1, n do
    for j = i + 1, n do
      local d = vector.len3(vector.sub3(pts[i], pts[j]))
      if d > size then size = d end
      if d <= 1e-9 * (1 + vector.len3(pts[i])) then
        return err("invalid_points", "points " .. i .. " and " .. j .. " coincide")
      end
    end
  end
  local ordered, order, nrm, centroid = projection.cyclic_order(pts)
  if not ordered then return err("invalid_points", "points are collinear") end
  local planar = 0
  for i = 1, n do
    local d = abs(vector.dot3(vector.sub3(ordered[i], centroid), nrm))
    if d > planar then planar = d end
  end
  if planar > projection.PLANARITY_TOL * size then
    return err("invalid_points", string.format("points are not coplanar (%.4g > %.4g)", planar, projection.PLANARITY_TOL * size))
  end
  -- convexity in the plane: every turn has the same sign (straight angles allowed)
  local max_cos, concave = 0, false
  for i = 1, n do
    local a = vector.sub3(ordered[i % n + 1], ordered[i])
    local b = vector.sub3(ordered[(i + 1) % n + 1], ordered[i % n + 1])
    local an, bn = vector.norm3(a), vector.norm3(b)
    if not (an and bn) then return err("invalid_points", "zero-length polygon edge") end
    local turn = vector.dot3(vector.cross3(an, bn), nrm)
    if turn < -projection.PLANARITY_TOL then concave = true end
    local back = vector.norm3(vector.sub3(ordered[(i - 2) % n + 1], ordered[i]))
    if back then
      local cs = abs(vector.dot3(an, back))
      if cs > max_cos then max_cos = cs end
    end
  end
  if concave then
    return err("invalid_points", "points do not form a convex polygon (one of them lies inside the others)")
  end
  -- rectangle diagnostics (not an error: any planar convex polygon is accepted)
  return ordered, { order = order, normal = nrm, centroid = centroid, size = size, count = n,
                    planarity = planar, is_rectangle = (n == 4 and max_cos < 1e-3), max_corner_cos = max_cos }
end
projection.validate_rect = projection.validate_points  -- old name

-- ----------------------------------------------------------- main function

-- Projects a planar convex polygon given by N >= 3 world points.
-- Returns { polygon = screen polygon (positive orientation), clipped_vertex_count,
--           behind_camera, active_planes, input (validate_points info), projection (P) }
--      or nil, { code, message; behind_camera count in not_visible }.
function projection.project_polygon(points, camera, proj, viewport)
  local pts, info = projection.validate_points(points)
  if not pts then return nil, info end
  local basis, e = projection.camera_basis(camera)
  if not basis then return nil, e end
  local P, e2 = projection.build(proj, viewport)
  if not P then return nil, e2 end

  local n = #pts
  local clip, behind = {}, 0
  for i = 1, n do
    local v = projection.to_view(basis, pts[i])
    if P.kind == "perspective" and v.z <= 0 then behind = behind + 1 end
    clip[i] = projection.to_clip(P, v)
  end

  local planes = polygon_clip.view_volume_planes(P.far ~= nil)
  local active = {}
  for k = 1, #planes do
    local pl = planes[k]
    for i = 1, n do
      local c = clip[i]
      if pl.a * c.x + pl.b * c.y + pl.c * c.z + pl.d * c.w < 0 then
        active[#active + 1] = pl.name
        break
      end
    end
  end

  local clipped = polygon_clip.clip_homogeneous(clip, planes)
  if #clipped == 0 then
    local _, e = err("not_visible", "rectangle is outside the view volume" ..
      (behind == n and " (all points behind the camera)" or ""))
    e.behind_camera = behind
    return nil, e
  end

  local screen = {}
  for i = 1, #clipped do
    local s, se = projection.clip_to_screen(P, clipped[i])
    if not s then return nil, se end
    screen[i] = s
  end
  local poly, pe = polygon.normalize(screen)
  if not poly then
    return err(pe, "projected polygon is degenerate (rectangle seen edge-on or too small)")
  end
  if polygon.min_width(poly) < projection.MIN_WIDTH_PX then
    return err("degenerate_polygon", "projected polygon is thinner than " .. projection.MIN_WIDTH_PX .. " px (edge-on)")
  end
  if not polygon.is_convex(poly) then
    return err("non_convex", "projected polygon is not convex")
  end
  return {
    polygon = poly,
    clipped_vertex_count = #clipped,
    behind_camera = behind,
    active_planes = active,
    input = info,
    projection = P,
  }
end

projection.project_rect = projection.project_polygon  -- old name

return projection
