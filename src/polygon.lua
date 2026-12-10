-- polygon.lua : 2D convex polygon operations in screen pixels.
--
-- Screen coordinates: origin at the top-left pixel corner, x to the right,
-- y down. "Positive" orientation means signed_area(poly) > 0, which is
-- clockwise as seen on screen. For a positive polygon the inside of edge
-- a->b is where cross(b - a, p - a) >= 0.

local vector = require("vector")
local abs, sqrt = math.abs, math.sqrt

local polygon = {}

polygon.DEFAULT_EPS = 1e-6      -- px, vertex merge / collinearity distance
polygon.DEFAULT_MIN_AREA = 1e-3 -- px^2, smaller polygons are degenerate

function polygon.signed_area(poly)
  local s = 0
  local n = #poly
  for i = 1, n do
    local a, b = poly[i], poly[i % n + 1]
    s = s + (a.x * b.y - b.x * a.y)
  end
  return s * 0.5
end

function polygon.area(poly) return abs(polygon.signed_area(poly)) end

function polygon.reverse(poly)
  local r = {}
  for i = #poly, 1, -1 do r[#r + 1] = poly[i] end
  return r
end

function polygon.copy(poly)
  local r = {}
  for i = 1, #poly do r[i] = { x = poly[i].x, y = poly[i].y } end
  return r
end

function polygon.is_finite(poly)
  if type(poly) ~= "table" then return false end
  for i = 1, #poly do
    if not vector.finite2(poly[i]) then return false end
  end
  return true
end

function polygon.bbox(poly)
  local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
  for i = 1, #poly do
    local p = poly[i]
    if p.x < x0 then x0 = p.x end
    if p.y < y0 then y0 = p.y end
    if p.x > x1 then x1 = p.x end
    if p.y > y1 then y1 = p.y end
  end
  return { x0 = x0, y0 = y0, x1 = x1, y1 = y1 }
end

-- distance from p to the infinite line through a, b (0 when a == b)
local function line_dist(a, b, p)
  local d = vector.sub2(b, a)
  local l = vector.len2(d)
  if l == 0 then return vector.dist2(a, p) end
  return abs(vector.cross2(d, vector.sub2(p, a))) / l
end

-- Removes duplicate and collinear vertices, makes the orientation positive.
-- Params: poly = any finite vertex list; eps, min_area = merge/collinearity and
--         degeneracy limits (defaults DEFAULT_EPS / DEFAULT_MIN_AREA, px).
-- Returns the normalized polygon (positive, clockwise on screen)
--      or nil, "degenerate_polygon" / "invalid_numbers".
function polygon.normalize(poly, eps, min_area)
  eps = eps or polygon.DEFAULT_EPS
  min_area = min_area or polygon.DEFAULT_MIN_AREA
  if not polygon.is_finite(poly) then return nil, "invalid_numbers" end

  -- 1. merge (near-)duplicate neighbours, including the closing pair
  local r = {}
  for i = 1, #poly do
    local p = poly[i]
    if #r == 0 or vector.dist2(r[#r], p) > eps then r[#r + 1] = { x = p.x, y = p.y } end
  end
  while #r > 1 and vector.dist2(r[1], r[#r]) <= eps do r[#r] = nil end

  -- 2. drop collinear vertices until stable
  local changed = true
  while changed and #r >= 3 do
    changed = false
    local n = #r
    for i = 1, n do
      local a, b, c = r[(i - 2) % n + 1], r[i], r[i % n + 1]
      if line_dist(a, c, b) <= eps then
        table.remove(r, i)
        changed = true
        break
      end
    end
  end

  if #r < 3 then return nil, "degenerate_polygon" end
  local area = polygon.signed_area(r)
  if area < 0 then r = polygon.reverse(r); area = -area end
  if area < min_area then return nil, "degenerate_polygon" end
  return r
end

-- True if positive-oriented and convex (every turn is a right turn on screen).
-- Params: poly = vertex list; eps = allowed concavity, scaled by edge lengths.
function polygon.is_convex(poly, eps)
  eps = eps or 1e-9
  local n = #poly
  if n < 3 then return false end
  if polygon.signed_area(poly) <= 0 then return false end
  for i = 1, n do
    local a, b, c = poly[i], poly[i % n + 1], poly[(i + 1) % n + 1]
    local e1, e2 = vector.sub2(b, a), vector.sub2(c, b)
    local scale = vector.len2(e1) * vector.len2(e2)
    if vector.cross2(e1, e2) < -eps * scale then return false end
  end
  return true
end

-- Unit half-planes { nx, ny, c } with inside: nx*x + ny*y + c >= 0
-- (signed distance in px). Requires positive orientation.
function polygon.halfplanes(poly)
  local hs = {}
  local n = #poly
  for i = 1, n do
    local a, b = poly[i], poly[i % n + 1]
    local dx, dy = b.x - a.x, b.y - a.y
    local l = sqrt(dx * dx + dy * dy)
    if l > 0 then
      local nx, ny = -dy / l, dx / l
      hs[#hs + 1] = { nx = nx, ny = ny, c = -(nx * a.x + ny * a.y), edge = i }
    end
  end
  return hs
end

-- Minimum signed distance of p to the polygon edges (>= 0 inside).
function polygon.inside_distance(poly, p)
  local hs = polygon.halfplanes(poly)
  local m = math.huge
  for i = 1, #hs do
    local h = hs[i]
    local d = h.nx * p.x + h.ny * p.y + h.c
    if d < m then m = d end
  end
  return m
end

function polygon.contains(poly, p, tol)
  return polygon.inside_distance(poly, p) >= -(tol or 0)
end

-- Max distance of any vertex of a outside polygon b (0 when a is inside b).
function polygon.max_outside(a, b)
  local m = 0
  for i = 1, #a do
    local d = -polygon.inside_distance(b, a[i])
    if d > m then m = d end
  end
  return m
end

-- Symmetric Hausdorff-style vertex check for two convex polygons:
-- every vertex of each lies inside the other within the returned distance.
function polygon.mutual_distance(a, b)
  local d1, d2 = polygon.max_outside(a, b), polygon.max_outside(b, a)
  if d1 > d2 then return d1 end
  return d2
end

-- Minimum width: smallest distance between an edge line and the farthest vertex.
function polygon.min_width(poly)
  local hs = polygon.halfplanes(poly)
  local w = math.huge
  for i = 1, #hs do
    local h, far = hs[i], 0
    for k = 1, #poly do
      local d = h.nx * poly[k].x + h.ny * poly[k].y + h.c
      if d > far then far = d end
    end
    if far < w then w = far end
  end
  return w
end

-- Per-edge flag: true when the edge lies on a viewport border line.
function polygon.border_edges(poly, width, height, eps)
  eps = eps or 1e-6
  local flags = {}
  local n = #poly
  local function on(v, target) return abs(v - target) <= eps end
  for i = 1, n do
    local a, b = poly[i], poly[i % n + 1]
    flags[i] = (on(a.x, 0) and on(b.x, 0)) or (on(a.x, width) and on(b.x, width))
      or (on(a.y, 0) and on(b.y, 0)) or (on(a.y, height) and on(b.y, height))
  end
  return flags
end

function polygon.to_string(poly)
  local s = ""
  for i = 1, #poly do
    if i > 1 then s = s .. " " end
    s = s .. vector.fmt2(poly[i])
  end
  return s
end

return polygon
