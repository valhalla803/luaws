-- luaws.frame
-- RFC 6455 WebSocket Frame Encoder & Streaming Decoder (Pure Lua)

local utils = require("luaws.utils")

local M = {}

local byte = string.byte
local char = string.char
local sub = string.sub
local concat = table.concat
local floor = math.floor

local band = utils.band
local bor = utils.bor
local bxor = utils.bxor
local lshift = utils.lshift
local rshift = utils.rshift

M.OPCODES = {
  CONTINUATION = 0x0,
  TEXT         = 0x1,
  BINARY       = 0x2,
  CLOSE        = 0x8,
  PING         = 0x9,
  PONG         = 0xA,
}

M.CLOSE_CODES = {
  NORMAL              = 1000,
  GOING_AWAY          = 1001,
  PROTOCOL_ERROR      = 1002,
  UNSUPPORTED_DATA    = 1003,
  NO_STATUS           = 1005,
  ABNORMAL_CLOSURE    = 1006,
  INVALID_PAYLOAD     = 1007,
  POLICY_VIOLATION    = 1008,
  MESSAGE_TOO_BIG     = 1009,
  MANDATORY_EXTENSION = 1010,
  INTERNAL_ERROR      = 1011,
}

local VALID_OPCODES = {
  [0x0] = true, [0x1] = true, [0x2] = true,
  [0x8] = true, [0x9] = true, [0xA] = true,
}

local function apply_mask(payload, mask_key)
  local len = #payload
  if len == 0 then return "" end
  local m1, m2, m3, m4 = byte(mask_key, 1, 4)
  local mask = { m1, m2, m3, m4 }
  local out = {}
  for i = 1, len do
    local k = mask[((i - 1) % 4) + 1]
    out[i] = char(bxor(byte(payload, i), k))
  end
  return concat(out)
end

M.apply_mask = apply_mask

function M.encode(payload, opcode, opts)
  payload = payload or ""
  opcode = opcode or M.OPCODES.TEXT
  opts = opts or {}

  if not VALID_OPCODES[opcode] then
    return nil, "invalid opcode: " .. tostring(opcode)
  end

  local fin = (opts.fin == nil) and true or opts.fin
  local masked = (opts.masked == nil) and true or opts.masked
  local len = #payload

  if opcode >= 0x8 then
    if not fin then return nil, "control frames must not be fragmented" end
    if len > 125 then return nil, "control frame payload must not exceed 125 bytes" end
  end

  local b1 = opcode
  if fin then b1 = bor(b1, 0x80) end
  if opts.rsv1 then b1 = bor(b1, 0x40) end
  if opts.rsv2 then b1 = bor(b1, 0x20) end
  if opts.rsv3 then b1 = bor(b1, 0x10) end

  local mask_bit = masked and 0x80 or 0x00
  local header

  if len <= 125 then
    header = char(b1, bor(mask_bit, len))
  elseif len <= 65535 then
    header = char(b1, bor(mask_bit, 126), band(rshift(len, 8), 0xff), band(len, 0xff))
  else
    local hi = floor(len / 4294967296)
    local lo = len % 4294967296
    header = char(
      b1, bor(mask_bit, 127),
      band(rshift(hi, 24), 0xff), band(rshift(hi, 16), 0xff), band(rshift(hi, 8), 0xff), band(hi, 0xff),
      band(rshift(lo, 24), 0xff), band(rshift(lo, 16), 0xff), band(rshift(lo, 8), 0xff), band(lo, 0xff)
    )
  end

  if masked then
    local mask_key = opts.mask_key or utils.random_bytes(4)
    if #mask_key ~= 4 then return nil, "mask_key must be exactly 4 bytes" end
    return header .. mask_key .. apply_mask(payload, mask_key)
  end

  return header .. payload
end

function M.decode(buffer, offset, opts)
  offset = offset or 1
  opts = opts or {}
  local buf_len = #buffer
  if (buf_len - offset + 1) < 2 then return nil, "incomplete" end

  local b1, b2 = byte(buffer, offset, offset + 1)
  local fin    = band(b1, 0x80) ~= 0
  local rsv1   = band(b1, 0x40) ~= 0
  local rsv2   = band(b1, 0x20) ~= 0
  local rsv3   = band(b1, 0x10) ~= 0
  local opcode = band(b1, 0x0f)

  if not VALID_OPCODES[opcode] then
    return nil, "protocol error: unknown opcode " .. tostring(opcode)
  end
  if not opts.allow_rsv and (rsv1 or rsv2 or rsv3) then
    return nil, "protocol error: non-zero RSV bits without negotiated extension"
  end

  local masked = band(b2, 0x80) ~= 0
  local payload_len = band(b2, 0x7f)
  local pos = offset + 2

  if opcode >= 0x8 then
    if not fin then return nil, "protocol error: fragmented control frame" end
    if payload_len > 125 then return nil, "protocol error: control frame payload exceeds 125 bytes" end
  end

  if payload_len == 126 then
    if buf_len - pos + 1 < 2 then return nil, "incomplete" end
    local p1, p2 = byte(buffer, pos, pos + 1)
    payload_len = bor(lshift(p1, 8), p2)
    pos = pos + 2
  elseif payload_len == 127 then
    if buf_len - pos + 1 < 8 then return nil, "incomplete" end
    local p1, p2, p3, p4, p5, p6, p7, p8 = byte(buffer, pos, pos + 7)
    if band(p1, 0x80) ~= 0 then return nil, "protocol error: most significant bit of 64-bit length must be 0" end
    local hi = bor(lshift(p1, 24), bor(lshift(p2, 16), bor(lshift(p3, 8), p4)))
    local lo = bor(lshift(p5, 24), bor(lshift(p6, 16), bor(lshift(p7, 8), p8)))
    payload_len = hi * 4294967296 + lo
    pos = pos + 8
  end

  if opts.max_payload_size and payload_len > opts.max_payload_size then
    return nil, "message too big: payload exceeds max_payload_size"
  end

  local mask_key
  if masked then
    if buf_len - pos + 1 < 4 then return nil, "incomplete" end
    mask_key = sub(buffer, pos, pos + 3)
    pos = pos + 4
  end

  if buf_len - pos + 1 < payload_len then return nil, "incomplete" end

  local payload = sub(buffer, pos, pos + payload_len - 1)
  if masked then payload = apply_mask(payload, mask_key) end

  if opcode == M.OPCODES.CLOSE and payload_len == 1 then
    return nil, "protocol error: close frame payload cannot be 1 byte"
  end

  return {
    fin = fin, rsv1 = rsv1, rsv2 = rsv2, rsv3 = rsv3,
    opcode = opcode, masked = masked, payload = payload,
  }, pos + payload_len
end

function M.encode_text(text, opts) return M.encode(text, M.OPCODES.TEXT, opts) end
function M.encode_binary(data, opts) return M.encode(data, M.OPCODES.BINARY, opts) end
function M.encode_ping(payload, opts) return M.encode(payload or "", M.OPCODES.PING, opts) end
function M.encode_pong(payload, opts) return M.encode(payload or "", M.OPCODES.PONG, opts) end

function M.encode_close(code, reason, opts)
  local payload = ""
  if code then
    payload = char(band(rshift(code, 8), 0xff), band(code, 0xff)) .. (reason or "")
  end
  return M.encode(payload, M.OPCODES.CLOSE, opts)
end

function M.decode_close(payload)
  if not payload or #payload == 0 then return nil, "" end
  if #payload == 1 then return nil, nil, "invalid close payload length" end
  local b1, b2 = byte(payload, 1, 2)
  return bor(lshift(b1, 8), b2), sub(payload, 3)
end

return M
