-- luaws
-- Modern pure-Lua WebSocket (RFC 6455) library with pluggable transports

local async = require("luaws.async")
local client = require("luaws.client")
local frame = require("luaws.frame")
local handshake = require("luaws.handshake")
local utils = require("luaws.utils")

local M = {
  _VERSION = "0.1.0",
  Client = client,
  AsyncClient = async.Client,
  AsyncPool = async.Pool,
  async = async,
  frame = frame,
  handshake = handshake,
  utils = utils,
  OPCODES = frame.OPCODES,
  CLOSE_CODES = frame.CLOSE_CODES,
}

function M.connect(url, opts)
  local ws, err = client.new(url, opts)
  if not ws then
    return nil, err
  end

  local ok, res = ws:connect()
  if not ok then
    return nil, res
  end

  return ws, res
end

return M
