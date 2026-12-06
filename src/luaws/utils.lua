-- luaws.utils
-- Cross-version bitwise operations, Base64, pure-Lua SHA-1 (RFC 3174), and random bytes.
-- Compatible with Lua 5.1, 5.2, 5.3, 5.4, and LuaJIT without C dependencies.

local M = {}

local byte = string.byte
local char = string.char
local sub = string.sub
local concat = table.concat
local floor = math.floor

local band, bor, bxor, bnot, lshift, rshift

local ok_bit, bit_lib = pcall(require, "bit")
if ok_bit and bit_lib and bit_lib.band then
  band = function(a, b) return bit_lib.band(a, b) % 4294967296 end
  bor = function(a, b) return bit_lib.bor(a, b) % 4294967296 end
  bxor = function(a, b) return bit_lib.bxor(a, b) % 4294967296 end
  bnot = function(a) return bit_lib.bnot(a) % 4294967296 end
  lshift = function(a, n) return bit_lib.lshift(a, n) % 4294967296 end
  rshift = function(a, n) return bit_lib.rshift(a, n) % 4294967296 end
else
  local ok_bit32, bit32_lib = pcall(require, "bit32")
  if ok_bit32 and bit32_lib and bit32_lib.band then
    band = bit32_lib.band
    bor = bit32_lib.bor
    bxor = bit32_lib.bxor
    bnot = bit32_lib.bnot
    lshift = bit32_lib.lshift
    rshift = bit32_lib.rshift
  else
    local loader = load or loadstring
    local fn = loader([[
      return {
        band = function(a, b) return (a & b) & 0xffffffff end,
        bor  = function(a, b) return (a | b) & 0xffffffff end,
        bxor = function(a, b) return (a ~ b) & 0xffffffff end,
        bnot = function(a)    return (~a) & 0xffffffff end,
        lshift = function(a, n) return (a << n) & 0xffffffff end,
        rshift = function(a, n) return (a & 0xffffffff) >> n end,
      }
    ]])
    if fn then
      local native = fn()
      band = native.band
      bor = native.bor
      bxor = native.bxor
      bnot = native.bnot
      lshift = native.lshift
      rshift = native.rshift
    else
      band = function(a, b)
        a, b = a % 4294967296, b % 4294967296
        local res, bitval = 0, 1
        while a > 0 and b > 0 do
          if a % 2 == 1 and b % 2 == 1 then res = res + bitval end
          a, b = floor(a / 2), floor(b / 2)
          bitval = bitval * 2
        end
        return res
      end
      bor = function(a, b)
        a, b = a % 4294967296, b % 4294967296
        local res, bitval = 0, 1
        while a > 0 or b > 0 do
          if a % 2 == 1 or b % 2 == 1 then res = res + bitval end
          a, b = floor(a / 2), floor(b / 2)
          bitval = bitval * 2
        end
        return res
      end
      bxor = function(a, b)
        a, b = a % 4294967296, b % 4294967296
        local res, bitval = 0, 1
        while a > 0 or b > 0 do
          if (a % 2) ~= (b % 2) then res = res + bitval end
          a, b = floor(a / 2), floor(b / 2)
          bitval = bitval * 2
        end
        return res
      end
      bnot = function(a) return 4294967295 - (a % 4294967296) end
      lshift = function(a, n)
        if n >= 32 then return 0 end
        return (a * (2 ^ n)) % 4294967296
      end
      rshift = function(a, n)
        if n >= 32 then return 0 end
        return floor((a % 4294967296) / (2 ^ n))
      end
    end
  end
end

local function rol32(val, n)
  return bor(lshift(val, n), rshift(val, 32 - n))
end

M.band, M.bor, M.bxor, M.bnot, M.lshift, M.rshift, M.rol32 = band, bor, bxor, bnot, lshift, rshift, rol32

local B64_CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

function M.base64_encode(data)
  local out = {}
  local len = #data
  local idx = 1
  for i = 1, len, 3 do
    local b1 = byte(data, i)
    local b2 = byte(data, i + 1)
    local b3 = byte(data, i + 2)
    local c1 = rshift(b1, 2)
    local c2 = bor(lshift(band(b1, 0x03), 4), b2 and rshift(b2, 4) or 0)
    out[idx] = sub(B64_CHARS, c1 + 1, c1 + 1)
    out[idx + 1] = sub(B64_CHARS, c2 + 1, c2 + 1)
    if b2 then
      local c3 = bor(lshift(band(b2, 0x0f), 2), b3 and rshift(b3, 6) or 0)
      out[idx + 2] = sub(B64_CHARS, c3 + 1, c3 + 1)
    else
      out[idx + 2] = "="
    end
    if b3 then
      local c4 = band(b3, 0x3f)
      out[idx + 3] = sub(B64_CHARS, c4 + 1, c4 + 1)
    else
      out[idx + 3] = "="
    end
    idx = idx + 4
  end
  return concat(out)
end

local function uint32_to_be(n)
  return char(band(rshift(n, 24), 0xff), band(rshift(n, 16), 0xff), band(rshift(n, 8), 0xff), band(n, 0xff))
end

function M.sha1(msg)
  local msg_len = #msg
  local bit_len_hi = floor(msg_len / 536870912)
  local bit_len_lo = (msg_len * 8) % 4294967296
  local pad_len = (55 - msg_len) % 64
  local padded = msg .. "\128" .. string.rep("\0", pad_len) .. uint32_to_be(bit_len_hi) .. uint32_to_be(bit_len_lo)
  local h0, h1, h2, h3, h4 = 0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0
  local w = {}
  for chunk_start = 1, #padded, 64 do
    for i = 0, 15 do
      local o = chunk_start + i * 4
      local b1, b2, b3, b4 = byte(padded, o, o + 3)
      w[i] = bor(lshift(b1, 24), bor(lshift(b2, 16), bor(lshift(b3, 8), b4)))
    end
    for i = 16, 79 do
      w[i] = rol32(bxor(bxor(w[i - 3], w[i - 8]), bxor(w[i - 14], w[i - 16])), 1)
    end
    local a, b, c, d, e = h0, h1, h2, h3, h4
    for i = 0, 79 do
      local f, k
      if i <= 19 then
        f, k = bor(band(b, c), band(bnot(b), d)), 0x5A827999
      elseif i <= 39 then
        f, k = bxor(b, bxor(c, d)), 0x6ED9EBA1
      elseif i <= 59 then
        f, k = bor(bor(band(b, c), band(b, d)), band(c, d)), 0x8F1BBCDC
      else
        f, k = bxor(b, bxor(c, d)), 0xCA62C1D6
      end
      local temp = (rol32(a, 5) + f + e + k + w[i]) % 4294967296
      e, d, c, b, a = d, c, rol32(b, 30), a, temp
    end
    h0 = (h0 + a) % 4294967296
    h1 = (h1 + b) % 4294967296
    h2 = (h2 + c) % 4294967296
    h3 = (h3 + d) % 4294967296
    h4 = (h4 + e) % 4294967296
  end
  return uint32_to_be(h0) .. uint32_to_be(h1) .. uint32_to_be(h2) .. uint32_to_be(h3) .. uint32_to_be(h4)
end

local seeded = false

function M.random_bytes(n)
  local f = io.open("/dev/urandom", "rb")
  if f then
    local bytes = f:read(n)
    f:close()
    if bytes and #bytes == n then return bytes end
  end
  if not seeded then
    math.randomseed(os.time() + floor(os.clock() * 1000000))
    seeded = true
  end
  local out = {}
  for i = 1, n do out[i] = char(math.random(0, 255)) end
  return concat(out)
end

return M
