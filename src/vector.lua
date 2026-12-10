-- vector.lua : 2D / 3D vector helpers.
--
-- In the game the vector math uses the engine's own functions (wl_make_vector,
-- wl_vector_add / _subtract / _multiply / _dot / _cross / _length / _normalize /
-- _distance / _lerp). A game Vector is a plain table {x, y, z}; 2D vectors are
-- the same tables with z = 0.
-- Outside the game (tests, tools) the pure-Lua versions below are used; they
-- are also exported as vector.lua_impl to mock the game functions.
-- vector.use_game_functions(false) switches back to the Lua versions.
--
-- Compatible with the Wild Life Lua 5.3 sandbox (no setmetatable, no
-- table.unpack, no math.atan2) and with LuaJIT / Lua 5.1+.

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

-- ---------------------------------------------------------------- backends

local LUA_NAMES = { "v2", "add2", "sub2", "scale2", "dot2", "cross2", "len2", "dist2", "lerp2", "norm2",
                    "v3", "add3", "sub3", "scale3", "dot3", "cross3", "len3", "lerp3", "norm3" }
vector.lua_impl = {}
for i = 1, #LUA_NAMES do vector.lua_impl[LUA_NAMES[i]] = vector[LUA_NAMES[i]] end

vector.GAME_FUNCTIONS = { "wl_make_vector", "wl_vector_add", "wl_vector_subtract", "wl_vector_multiply",
                          "wl_vector_dot", "wl_vector_cross", "wl_vector_length", "wl_vector_normalize",
                          "wl_vector_distance", "wl_vector_lerp" }

-- 2D tables created by this project have no z; the engine reads x, y, z.
local function z0(a)
  if a.z == nil then a.z = 0 end
  return a
end

local function bind_game()
  vector.v2 = function(x, y) return wl_make_vector(x, y, 0) end
  vector.add2 = function(a, b) return wl_vector_add(z0(a), z0(b)) end
  vector.sub2 = function(a, b) return wl_vector_subtract(z0(a), z0(b)) end
  vector.scale2 = function(a, s) return wl_vector_multiply(z0(a), s) end
  vector.dot2 = function(a, b) return wl_vector_dot(z0(a), z0(b)) end
  vector.cross2 = function(a, b) return wl_vector_cross(z0(a), z0(b)).z end
  vector.len2 = function(a) return wl_vector_length(z0(a)) end
  vector.dist2 = function(a, b) return wl_vector_distance(z0(a), z0(b)) end
  vector.lerp2 = function(a, b, t) return wl_vector_lerp(z0(a), z0(b), t) end
  vector.norm2 = function(a)
    local l = vector.len2(a)
    if not (l > 0) or not vector.is_finite(l) then return nil end
    return wl_vector_normalize(a)
  end
  vector.v3 = function(x, y, z) return wl_make_vector(x, y, z) end
  vector.add3 = function(a, b) return wl_vector_add(a, b) end
  vector.sub3 = function(a, b) return wl_vector_subtract(a, b) end
  vector.scale3 = function(a, s) return wl_vector_multiply(a, s) end
  vector.dot3 = function(a, b) return wl_vector_dot(a, b) end
  vector.cross3 = function(a, b) return wl_vector_cross(a, b) end
  vector.len3 = function(a) return wl_vector_length(a) end
  vector.lerp3 = function(a, b, t) return wl_vector_lerp(a, b, t) end
  vector.norm3 = function(a)
    local l = vector.len3(a)
    if not (l > 0) or not vector.is_finite(l) then return nil end
    return wl_vector_normalize(a)
  end
end

-- on = true (default): use the game functions if they all exist.
-- Returns true when the game functions are in use.
function vector.use_game_functions(on)
  local all = on ~= false and wl_make_vector ~= nil and wl_vector_add ~= nil and wl_vector_subtract ~= nil
    and wl_vector_multiply ~= nil and wl_vector_dot ~= nil and wl_vector_cross ~= nil
    and wl_vector_length ~= nil and wl_vector_normalize ~= nil and wl_vector_distance ~= nil
    and wl_vector_lerp ~= nil
  if all then
    bind_game()
  else
    for i = 1, #LUA_NAMES do vector[LUA_NAMES[i]] = vector.lua_impl[LUA_NAMES[i]] end
  end
  vector.using_game_functions = all
  return all
end

vector.use_game_functions(true)

return vector
