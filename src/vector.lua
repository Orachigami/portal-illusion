-- vector.lua : 2D / 3D vector helpers, pure Lua.
--
-- One implementation everywhere: the game shares a single Lua context, so these
-- functions run in the game as they do in the tests and tools. The engine's
-- wl_vector_* math is not used and nothing is rebound at load time; the values
-- the engine hands us (object positions, camera, UI scale) are the only place
-- where single precision can enter, and the tests round those inputs to float32.
--
-- Compatible with the Wild Life Lua 5.3 sandbox (no setmetatable, no
-- table.unpack, no math.atan2) and with LuaJIT / Lua 5.1+.
-- vector.atan2 below replaces math.atan2, which the sandbox does not have.

local vector = {}

local sqrt, abs, atan, pi = math.sqrt, math.abs, math.atan, math.pi
local HUGE = math.huge

-- ---------------------------------------------------------------- numbers

function vector.is_finite(n)
  return type(n) == "number" and n == n and n ~= HUGE and n ~= -HUGE
end

-- Two-argument arctangent. In Lua 5.3 math.atan(y, x) already accepts the two
-- arguments (x defaults to 1, quadrants and x == 0 handled), so on 5.3 this
-- wrapper is only a thin re-export; the explicit branch form is kept for Lua 5.1 /
-- LuaJIT / the game sandbox, where math.atan takes a single argument.
function vector.atan2(y, x)
  if x > 0 then return atan(y / x) end
  if x < 0 then
    if y >= 0 then return atan(y / x) + pi end
    return atan(y / x) - pi
  end
  if y > 0 then return pi / 2 end
  if y < 0 then return -pi / 2 end
  return 0
end

-- ---------------------------------------------------------------- 2D

function vector.v2(x, y) return { x = x, y = y } end
function vector.add2(a, b) return { x = a.x + b.x, y = a.y + b.y } end
function vector.sub2(a, b) return { x = a.x - b.x, y = a.y - b.y } end
function vector.scale2(a, s) return { x = a.x * s, y = a.y * s } end
function vector.dot2(a, b) return a.x * b.x + a.y * b.y end
-- z component of the 3D cross product (a.x, a.y, 0) x (b.x, b.y, 0)
function vector.cross2(a, b) return a.x * b.y - a.y * b.x end
function vector.len2(a) return sqrt(a.x * a.x + a.y * a.y) end
function vector.dist2(a, b) return vector.len2(vector.sub2(a, b)) end
function vector.lerp2(a, b, t) return { x = a.x + (b.x - a.x) * t, y = a.y + (b.y - a.y) * t } end
-- left normal (rotate by +90 deg in a y-up frame; in screen y-down it is "right")
function vector.perp2(a) return { x = -a.y, y = a.x } end

function vector.norm2(a)
  local l = vector.len2(a)
  if not (l > 0) or not vector.is_finite(l) then return nil end
  return { x = a.x / l, y = a.y / l }
end

function vector.finite2(a)
  return type(a) == "table" and vector.is_finite(a.x) and vector.is_finite(a.y)
end

-- ---------------------------------------------------------------- 3D

function vector.v3(x, y, z) return { x = x, y = y, z = z } end
function vector.add3(a, b) return { x = a.x + b.x, y = a.y + b.y, z = a.z + b.z } end
function vector.sub3(a, b) return { x = a.x - b.x, y = a.y - b.y, z = a.z - b.z } end
function vector.scale3(a, s) return { x = a.x * s, y = a.y * s, z = a.z * s } end
function vector.dot3(a, b) return a.x * b.x + a.y * b.y + a.z * b.z end
function vector.cross3(a, b)
  return { x = a.y * b.z - a.z * b.y, y = a.z * b.x - a.x * b.z, z = a.x * b.y - a.y * b.x }
end
function vector.len3(a) return sqrt(a.x * a.x + a.y * a.y + a.z * a.z) end
function vector.lerp3(a, b, t)
  return { x = a.x + (b.x - a.x) * t, y = a.y + (b.y - a.y) * t, z = a.z + (b.z - a.z) * t }
end

function vector.norm3(a)
  local l = vector.len3(a)
  if not (l > 0) or not vector.is_finite(l) then return nil end
  return { x = a.x / l, y = a.y / l, z = a.z / l }
end

function vector.finite3(a)
  return type(a) == "table" and vector.is_finite(a.x) and vector.is_finite(a.y) and vector.is_finite(a.z)
end

-- Accept {x=,y=,z=} or {1,2,3}; returns a fresh {x,y,z} table or nil.
function vector.to3(p)
  if type(p) ~= "table" then return nil end
  local x, y, z = p.x, p.y, p.z
  if x == nil then x, y, z = p[1], p[2], p[3] end
  local v = { x = x, y = y, z = z }
  if not vector.finite3(v) then return nil end
  return v
end

function vector.fmt2(a)
  return string.format("(%.3f, %.3f)", a.x, a.y)
end

return vector
