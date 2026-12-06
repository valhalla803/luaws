-- luaws.client
-- Pure-Lua RFC 6455 WebSocket Client with pluggable transports

local frame = require("luaws.frame")
local handshake = require("luaws.handshake")

local M = {}
M.__index = M

local concat = table.concat
local sub = string.sub

function M.new(url, opts)
  opts = opts or {}
  local parsed, err = handshake.parse_url(url)
  if not parsed then
    return nil, err
  end

  local transport = opts.transport
  if not transport then
    local luasocket = require("luaws.transport.luasocket")
    transport = luasocket.new({
      timeout = opts.timeout or 5,
      ssl_params = opts.ssl_params,
    })
  end

  return setmetatable({
    url = url,
    parsed_url = parsed,
    transport = transport,
    protocols = opts.protocols,
    headers = opts.headers,
    origin = opts.origin,
    timeout = opts.timeout or 5,
    max_payload_size = opts.max_payload_size,
    auto_pong = (opts.auto_pong == nil) and true or opts.auto_pong,
    on_open = opts.on_open,
    on_message = opts.on_message,
    on_close = opts.on_close,
    on_error = opts.on_error,
    state = "CLOSED",
    buffer = "",
    response_headers = nil,
  }, M)
end

local function emit_error(self, err)
  if self.on_error then
    self.on_error(err)
  end
  return nil, err
end

function M:connect()
  if self.state == "OPEN" then
    return true
  end

  self.state = "CONNECTING"
  local u = self.parsed_url

  local ok_conn, conn_err = self.transport:connect(u.host, u.port, {
    tls = u.tls,
    timeout = self.timeout,
  })
  if not ok_conn then
    self.state = "CLOSED"
    return emit_error(self, conn_err)
  end

  local req, sec_key = handshake.build_client_request({
    host_header = u.host_header,
    path = u.path,
    protocols = self.protocols,
    origin = self.origin,
    headers = self.headers,
  })

  local ok_send, send_err = self.transport:send(req)
  if not ok_send then
    self.transport:close()
    self.state = "CLOSED"
    return emit_error(self, send_err)
  end

  local raw = ""
  while true do
    local ok_hs, res_headers, leftover = handshake.validate_server_response(raw, sec_key)
    if ok_hs then
      self.response_headers = res_headers
      self.buffer = leftover or ""
      self.state = "OPEN"
      if self.on_open then
        self.on_open(res_headers)
      end
      return true, res_headers
    elseif res_headers ~= "incomplete" then
      self.transport:close()
      self.state = "CLOSED"
      return emit_error(self, res_headers)
    end

    local chunk, recv_err = self.transport:receive(1024)
    if not chunk then
      self.transport:close()
      self.state = "CLOSED"
      return emit_error(self, recv_err or "connection closed during handshake")
    end
    raw = raw .. chunk
  end
end

function M:send(payload, opcode, opts)
  if self.state ~= "OPEN" then
    return nil, "client is not open"
  end

  opts = opts or {}
  if opts.masked == nil then
    opts.masked = true
  end

  local encoded, err = frame.encode(payload, opcode or frame.OPCODES.TEXT, opts)
  if not encoded then
    return emit_error(self, err)
  end

  local sent, send_err = self.transport:send(encoded)
  if not sent then
    return emit_error(self, send_err)
  end

  return sent
end

function M:send_text(text, opts)
  return self:send(text, frame.OPCODES.TEXT, opts)
end

function M:send_binary(data, opts)
  return self:send(data, frame.OPCODES.BINARY, opts)
end

function M:ping(payload)
  return self:send(payload or "", frame.OPCODES.PING, { masked = true })
end

function M:pong(payload)
  return self:send(payload or "", frame.OPCODES.PONG, { masked = true })
end

local function read_next_frame(self)
  while true do
    local f, next_off = frame.decode(self.buffer, 1, {
      max_payload_size = self.max_payload_size,
    })

    if f then
      self.buffer = sub(self.buffer, next_off)
      return f
    elseif next_off ~= "incomplete" then
      return nil, next_off
    end

    local chunk, recv_err = self.transport:receive(4096)
    if not chunk then
      return nil, recv_err or "closed"
    end
    self.buffer = self.buffer .. chunk
  end
end

function M:receive()
  if self.state ~= "OPEN" then
    return nil, "client is not open"
  end

  local fragments = nil
  local msg_opcode = nil

  while true do
    local f, err = read_next_frame(self)
    if not f then
      self.state = "CLOSED"
      self.transport:close()
      return emit_error(self, err)
    end

    if f.opcode == frame.OPCODES.PING then
      if self.auto_pong then
        self:pong(f.payload)
      end
    elseif f.opcode == frame.OPCODES.PONG then
      -- Ignore unsolicited or matched pong frames during message read
    elseif f.opcode == frame.OPCODES.CLOSE then
      local code, reason = frame.decode_close(f.payload)
      if self.state == "OPEN" then
        local reply = frame.encode_close(code or frame.CLOSE_CODES.NORMAL, reason or "", { masked = true })
        if reply then
          self.transport:send(reply)
        end
      end
      self.state = "CLOSED"
      self.transport:close()
      if self.on_close then
        self.on_close(code, reason)
      end
      return nil, "closed", code, reason
    elseif f.opcode == frame.OPCODES.CONTINUATION then
      if not fragments then
        self:close(frame.CLOSE_CODES.PROTOCOL_ERROR, "unexpected continuation frame")
        return emit_error(self, "protocol error: unexpected continuation frame")
      end
      fragments[#fragments + 1] = f.payload
      if f.fin then
        local full_msg = concat(fragments)
        if self.on_message then
          self.on_message(full_msg, msg_opcode)
        end
        return full_msg, msg_opcode
      end
    else
      if fragments then
        self:close(frame.CLOSE_CODES.PROTOCOL_ERROR, "expected continuation frame")
        return emit_error(self, "protocol error: expected continuation frame")
      end
      if f.fin then
        if self.on_message then
          self.on_message(f.payload, f.opcode)
        end
        return f.payload, f.opcode
      else
        msg_opcode = f.opcode
        fragments = { f.payload }
      end
    end
  end
end

function M:close(code, reason)
  if self.state == "CLOSED" then
    return true
  end

  local close_frame = frame.encode_close(code or frame.CLOSE_CODES.NORMAL, reason or "", { masked = true })
  if close_frame and self.state == "OPEN" then
    self.transport:send(close_frame)
  end

  self.state = "CLOSED"
  self.transport:close()
  if self.on_close then
    self.on_close(code or frame.CLOSE_CODES.NORMAL, reason or "")
  end
  return true
end

return M
