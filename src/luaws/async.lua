-- luaws.async
-- Event-driven asynchronous WebSocket client, JSON-RPC/CDP helper, and concurrent scraping pool

local frame = require("luaws.frame")
local handshake = require("luaws.handshake")
local luv_transport = require("luaws.transport.luv")

local M = {}

local concat = table.concat
local sub = string.sub

local function resolve_json(opts)
  if opts.json_encode and opts.json_decode then
    return opts.json_encode, opts.json_decode
  end
  local ok_cjson, cjson = pcall(require, "cjson")
  if ok_cjson and cjson then
    return cjson.encode, cjson.decode
  end
  local ok_dk, dkjson = pcall(require, "dkjson")
  if ok_dk and dkjson then
    return dkjson.encode, dkjson.decode
  end
  return nil, nil
end

--------------------------------------------------------------------------------
-- AsyncClient: Non-blocking event-driven WebSocket client (for luv / CDP / streams)
--------------------------------------------------------------------------------

local AsyncClient = {}
AsyncClient.__index = AsyncClient
M.Client = AsyncClient

function AsyncClient.new(url, opts)
  opts = opts or {}
  local parsed, err = handshake.parse_url(url)
  if not parsed then
    return nil, err
  end

  local transport = opts.transport
  if not transport then
    local t, terr = luv_transport.new({ uv = opts.uv, timeout_ms = opts.timeout_ms })
    if not t then
      return nil, terr
    end
    transport = t
  end

  local json_encode, json_decode = resolve_json(opts)

  return setmetatable({
    url = url,
    parsed_url = parsed,
    transport = transport,
    protocols = opts.protocols,
    headers = opts.headers,
    origin = opts.origin,
    timeout_ms = opts.timeout_ms or 5000,
    max_payload_size = opts.max_payload_size,
    auto_pong = (opts.auto_pong == nil) and true or opts.auto_pong,
    on_open = opts.on_open,
    on_message = opts.on_message,
    on_pong = opts.on_pong,
    on_close = opts.on_close,
    on_error = opts.on_error,
    json_encode = json_encode,
    json_decode = json_decode,
    state = "CLOSED",
    buffer = "",
    handshake_buf = "",
    sec_key = nil,
    fragments = nil,
    frag_opcode = nil,
    rpc_seq = 0,
    rpc_pending = {},
  }, AsyncClient)
end

local function fail_pending_rpc(self, err)
  local pending = self.rpc_pending
  self.rpc_pending = {}
  for _, cb in pairs(pending) do
    cb(nil, err)
  end
end

local function emit_error(self, err)
  if self.on_error then
    self.on_error(err)
  end
end

local function dispatch_message(self, payload, opcode)
  -- Match pending JSON-RPC / Chrome DevTools Protocol responses by id
  if opcode == frame.OPCODES.TEXT and self.json_decode and next(self.rpc_pending) ~= nil then
    local ok, decoded = pcall(self.json_decode, payload)
    if ok and type(decoded) == "table" and decoded.id ~= nil then
      local cb = self.rpc_pending[decoded.id]
      if cb then
        self.rpc_pending[decoded.id] = nil
        if decoded.error then
          cb(nil, decoded.error)
        else
          cb(decoded.result or decoded)
        end
      end
    end
  end

  if self.on_message then
    self.on_message(payload, opcode)
  end
end

local function process_frames(self)
  while self.state == "OPEN" do
    local f, next_off = frame.decode(self.buffer, 1, {
      max_payload_size = self.max_payload_size,
    })

    if not f then
      if next_off == "incomplete" then
        return
      end
      self:close(frame.CLOSE_CODES.PROTOCOL_ERROR, next_off)
      emit_error(self, next_off)
      return
    end

    self.buffer = sub(self.buffer, next_off)

    if f.opcode == frame.OPCODES.PING then
      if self.auto_pong then
        self:pong(f.payload)
      end
    elseif f.opcode == frame.OPCODES.PONG then
      if self.on_pong then
        self.on_pong(f.payload)
      end
    elseif f.opcode == frame.OPCODES.CLOSE then
      local code, reason = frame.decode_close(f.payload)
      local reply = frame.encode_close(code or frame.CLOSE_CODES.NORMAL, reason or "", { masked = true })
      if reply then
        self.transport:send(reply)
      end
      self.state = "CLOSED"
      self.transport:close()
      fail_pending_rpc(self, "closed")
      if self.on_close then
        self.on_close(code, reason)
      end
      return
    elseif f.opcode == frame.OPCODES.CONTINUATION then
      if not self.fragments then
        self:close(frame.CLOSE_CODES.PROTOCOL_ERROR, "unexpected continuation frame")
        emit_error(self, "protocol error: unexpected continuation frame")
        return
      end
      self.fragments[#self.fragments + 1] = f.payload
      if f.fin then
        local full = concat(self.fragments)
        local op = self.frag_opcode
        self.fragments = nil
        self.frag_opcode = nil
        dispatch_message(self, full, op)
      end
    else
      if self.fragments then
        self:close(frame.CLOSE_CODES.PROTOCOL_ERROR, "expected continuation frame")
        emit_error(self, "protocol error: expected continuation frame")
        return
      end
      if f.fin then
        dispatch_message(self, f.payload, f.opcode)
      else
        self.frag_opcode = f.opcode
        self.fragments = { f.payload }
      end
    end
  end
end

function AsyncClient:connect()
  if self.state == "OPEN" or self.state == "CONNECTING" then
    return true
  end

  self.state = "CONNECTING"
  local u = self.parsed_url

  self.transport:connect_async(u.host, u.port, {
    tls = u.tls,
    timeout_ms = self.timeout_ms,
  }, function(ok_conn, conn_err)
    if not ok_conn then
      self.state = "CLOSED"
      emit_error(self, conn_err)
      return
    end

    local req, sec_key = handshake.build_client_request({
      host_header = u.host_header,
      path = u.path,
      protocols = self.protocols,
      origin = self.origin,
      headers = self.headers,
    })
    self.sec_key = sec_key
    self.handshake_buf = ""

    self.transport:read_start(function(chunk)
      if self.state == "CONNECTING" then
        self.handshake_buf = self.handshake_buf .. chunk
        local ok_hs, res_headers, leftover = handshake.validate_server_response(self.handshake_buf, self.sec_key)
        if ok_hs then
          self.state = "OPEN"
          self.handshake_buf = ""
          self.buffer = leftover or ""
          if self.on_open then
            self.on_open(res_headers)
          end
          if #self.buffer > 0 then
            process_frames(self)
          end
        elseif res_headers ~= "incomplete" then
          self.state = "CLOSED"
          self.transport:close()
          emit_error(self, res_headers)
        end
      elseif self.state == "OPEN" then
        self.buffer = self.buffer .. chunk
        process_frames(self)
      end
    end, function(eof_err)
      if self.state ~= "CLOSED" then
        self.state = "CLOSED"
        fail_pending_rpc(self, eof_err or "closed")
        if self.on_close then
          self.on_close(frame.CLOSE_CODES.ABNORMAL_CLOSURE, eof_err or "closed")
        end
      end
    end)

    self.transport:send(req)
  end)

  return true
end

function AsyncClient:send(payload, opcode, opts, cb)
  if self.state ~= "OPEN" then
    if cb then cb(nil, "client is not open") end
    return nil, "client is not open"
  end
  opts = opts or {}
  if opts.masked == nil then
    opts.masked = true
  end
  local encoded, err = frame.encode(payload, opcode or frame.OPCODES.TEXT, opts)
  if not encoded then
    if cb then cb(nil, err) end
    return nil, err
  end
  return self.transport:send(encoded, cb)
end

function AsyncClient:send_text(text, cb)
  return self:send(text, frame.OPCODES.TEXT, nil, cb)
end

function AsyncClient:send_binary(data, cb)
  return self:send(data, frame.OPCODES.BINARY, nil, cb)
end

function AsyncClient:ping(payload, cb)
  return self:send(payload or "", frame.OPCODES.PING, { masked = true }, cb)
end

function AsyncClient:pong(payload, cb)
  return self:send(payload or "", frame.OPCODES.PONG, { masked = true }, cb)
end

-- JSON-RPC / Chrome DevTools Protocol (CDP) async request helper for web scraping
function AsyncClient:request_rpc(method, params, cb)
  if not self.json_encode or not self.json_decode then
    local err = "json_encode and json_decode are required for request_rpc (install cjson or dkjson)"
    if cb then cb(nil, err) end
    return nil, err
  end
  if self.state ~= "OPEN" then
    if cb then cb(nil, "client is not open") end
    return nil, "client is not open"
  end

  self.rpc_seq = self.rpc_seq + 1
  local id = self.rpc_seq
  if cb then
    self.rpc_pending[id] = cb
  end

  local payload = self.json_encode({
    id = id,
    method = method,
    params = params or {},
  })
  return self:send_text(payload)
end

function AsyncClient:close(code, reason)
  if self.state == "CLOSED" then
    return true
  end
  local close_f = frame.encode_close(code or frame.CLOSE_CODES.NORMAL, reason or "", { masked = true })
  if close_f and self.state == "OPEN" then
    self.transport:send(close_f)
  end
  self.state = "CLOSED"
  self.transport:close()
  fail_pending_rpc(self, "closed")
  if self.on_close then
    self.on_close(code or frame.CLOSE_CODES.NORMAL, reason or "")
  end
  return true
end

--------------------------------------------------------------------------------
-- AsyncPool: Concurrent WebSocket scraper pool with max_concurrency control
--------------------------------------------------------------------------------

local AsyncPool = {}
AsyncPool.__index = AsyncPool
M.Pool = AsyncPool

function AsyncPool.new(opts)
  opts = opts or {}
  return setmetatable({
    max_concurrency = opts.max_concurrency or 5,
    client_opts = opts.client_opts or {},
    transport_factory = opts.transport_factory,
    on_target = opts.on_target,
    on_done = opts.on_done,
    queue = {},
    active = 0,
    results = {},
    peak_concurrency = 0,
  }, AsyncPool)
end

function AsyncPool:add(url, meta)
  self.queue[#self.queue + 1] = { url = url, meta = meta }
end

function AsyncPool:start()
  local next_idx = 1

  local function pump()
    while self.active < self.max_concurrency and next_idx <= #self.queue do
      local idx = next_idx
      next_idx = next_idx + 1
      local item = self.queue[idx]
      self.active = self.active + 1
      if self.active > self.peak_concurrency then
        self.peak_concurrency = self.active
      end

      local finished = false
      local function mark_done(result, err)
        if finished then
          return
        end
        finished = true
        self.results[idx] = { url = item.url, meta = item.meta, result = result, err = err }
        self.active = self.active - 1
        pump()
        if self.active == 0 and next_idx > #self.queue and self.on_done then
          self.on_done(self.results)
        end
      end

      local opts = {}
      for k, v in pairs(self.client_opts) do
        opts[k] = v
      end
      if self.transport_factory then
        opts.transport = self.transport_factory(item.url, item.meta)
      end

      local client, cerr = AsyncClient.new(item.url, opts)
      if not client then
        mark_done(nil, cerr)
      else
        client.on_open = function(headers)
          if self.on_target then
            self.on_target(client, item, mark_done, headers)
          else
            client:close()
            mark_done(headers)
          end
        end
        client.on_error = function(err)
          mark_done(nil, err)
        end
        client:connect()
      end
    end

    if self.active == 0 and next_idx > #self.queue and self.on_done then
      self.on_done(self.results)
    end
  end

  pump()
end

M.run = luv_transport.run

return M
