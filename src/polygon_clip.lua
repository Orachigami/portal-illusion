-- polygon_clip.lua : Sutherland-Hodgman polygon clipping.
--
-- clip_homogeneous : clips a polygon of clip-space vertices {x,y,z,w} against
--                    planes a*x + b*y + c*z + d*w >= 0 (inside). No division
--                    happens here, so points behind the camera are safe.
--                    Params: poly = clip-space vertex list; planes = view_volume_planes.
--                    Returns the clipped vertex list, possibly empty.
-- clip_halfplanes  : clips a 2D polygon against half-planes nx*x + ny*y + c >= 0.
--                    Params: poly = 2D vertex list; halfplanes = polygon.halfplanes.
--                    Returns the clipped vertex list, possibly empty.
--
-- Both accept any number of input vertices and return a new vertex list
-- (possibly empty). New vertices are linear interpolations at the edge
-- intersections, so all other per-vertex values are interpolated too.

local polygon_clip = {}

-- Standard clip-space volume:  -w <= x <= w,  -w <= y <= w,  -w <= z (near),
-- and z <= w (far) when with_far is true.
function polygon_clip.view_volume_planes(with_far)
  local planes = {
    { a = 1,  b = 0,  c = 0, d = 1, name = "left" },
    { a = -1, b = 0,  c = 0, d = 1, name = "right" },
    { a = 0,  b = 1,  c = 0, d = 1, name = "bottom" },
    { a = 0,  b = -1, c = 0, d = 1, name = "top" },
    { a = 0,  b = 0,  c = 1, d = 1, name = "near" },
  }
  if with_far then
    planes[#planes + 1] = { a = 0, b = 0, c = -1, d = 1, name = "far" }
  end
  return planes
end

local function lerp4(p, q, t)
  return {
    x = p.x + (q.x - p.x) * t,
    y = p.y + (q.y - p.y) * t,
    z = p.z + (q.z - p.z) * t,
    w = p.w + (q.w - p.w) * t,
  }
end

local function dist4(pl, p)
  return pl.a * p.x + pl.b * p.y + pl.c * p.z + pl.d * p.w
end

-- One plane pass. Inside: dist >= 0.
local function clip_one(poly, dist, lerp, plane)
  local out = {}
  local n = #poly
  if n == 0 then return out end
  local prev = poly[n]
  local dprev = dist(plane, prev)
  for i = 1, n do
    local cur = poly[i]
    local dcur = dist(plane, cur)
    if dcur >= 0 then
      if dprev < 0 then
        -- entering: dprev < 0 <= dcur, so dprev - dcur < 0 and t is in [0, 1)
        out[#out + 1] = lerp(prev, cur, dprev / (dprev - dcur))
      end
      out[#out + 1] = cur
    elseif dprev >= 0 then
      -- leaving: dprev >= 0 > dcur
      out[#out + 1] = lerp(prev, cur, dprev / (dprev - dcur))
    end
    prev, dprev = cur, dcur
  end
  return out
end

function polygon_clip.clip_homogeneous(poly, planes)
  local out = poly
  for i = 1, #planes do
    out = clip_one(out, dist4, lerp4, planes[i])
    if #out == 0 then break end
  end
  return out
end

local function lerp2(p, q, t)
  return { x = p.x + (q.x - p.x) * t, y = p.y + (q.y - p.y) * t }
end

local function dist2(h, p)
  return h.nx * p.x + h.ny * p.y + h.c
end

function polygon_clip.clip_halfplanes(poly, halfplanes)
  local out = poly
  for i = 1, #halfplanes do
    out = clip_one(out, dist2, lerp2, halfplanes[i])
    if #out == 0 then break end
  end
  return out
end

return polygon_clip
