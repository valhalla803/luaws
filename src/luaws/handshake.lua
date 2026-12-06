-- luaws.handshake
-- RFC 6455 HTTP/1.1 WebSocket Upgrade Handshake (Client & Server)

local utils = require("luaws.utils")

local M = {}

local concat = table.concat
local lower = string.lower
local match = string.match
local find = string.find
local sub = string.sub
local format = string.format

M.GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

function M.generate_key()
  return utils.base64_encode(utils.random_bytes(16))
end

function M.compute_accept(sec_key)
  return utils.base64_encode(utils.sha1(sec_key .. M.GUID))
end

function M.parse_url(url)
  if type(url) ~= "string" then
    return nil, "url must be a string"
  end

  local scheme, rest = match(url, "^(wss?)://(.+)$")
  if not scheme then
    return nil, "invalid WebSocket URL scheme (expected ws:// or wss://)"
  end

  local authority, path = match(rest, "^([^/]+)(/.*)$")
  if not authority then
    authority = rest
    path = "/"
  end

  local host, port_str
  if sub(authority, 1, 1) == "[" then
    host, port_str = match(authority, "^(%[[^%]]+%]):?(%d*)$")
  else
    host, port_str = match(authority, "^([^:]+):?(%d*)$")
  end

  if not host or host == "" then
    return nil, "invalid host in WebSocket URL"
  end

  local default_port = (scheme == "wss") and 443 or 80
  local port = (port_str and port_str ~= "") and tonumber(port_str) or default_port

  return {
    scheme = scheme,
    tls = (scheme == "wss"),
    host = host,
    port = port,
    path = path,
    host_header = (port == default_port) and host or (host .. ":" .. tostring(port)),
  }
end

local function trim(s)
  return match(s, "^%s*(.-)%s*$")
end

local function parse_headers(header_block)
  local headers = {}
  for line in string.gmatch(header_block, "([^\r\n]+)") do
    local k, v = match(line, "^([^:]+):(.*)$")
    if k and v then
      local lk = lower(trim(k))
      local tv = trim(v)
      if headers[lk] then
        headers[lk] = headers[lk] .. ", " .. tv
      else
        headers[lk] = tv
      end
    end
  end
  return headers
end

local function has_token(header_val, token)
  if not header_val then return false end
  local target = lower(token)
  for part in string.gmatch(lower(header_val), "([^,]+)") do
    if trim(part) == target then return true end
  end
  return false
end

function M.build_client_request(opts)
  assert(opts and opts.host_header, "host_header is required")
  local path = opts.path or "/"
  local key = opts.key or M.generate_key()

  local lines = {
    format("GET %s HTTP/1.1", path),
    format("Host: %s", opts.host_header),
    "Upgrade: websocket",
    "Connection: Upgrade",
    format("Sec-WebSocket-Key: %s", key),
    "Sec-WebSocket-Version: 13",
  }

  if opts.protocols then
    local proto_str = type(opts.protocols) == "table" and concat(opts.protocols, ", ") or tostring(opts.protocols)
    lines[#lines + 1] = format("Sec-WebSocket-Protocol: %s", proto_str)
  end

  if opts.origin then
    lines[#lines + 1] = format("Origin: %s", opts.origin)
  end

  if opts.headers then
    for k, v in pairs(opts.headers) do
      lines[#lines + 1] = format("%s: %s", k, tostring(v))
    end
  end

  lines[#lines + 1] = ""
  lines[#lines + 1] = ""

  return concat(lines, "\r\n"), key
end

function M.validate_server_response(raw_buffer, expected_key)
  local header_end = find(raw_buffer, "\r\n\r\n", 1, true)
  if not header_end then return nil, "incomplete" end

  local head = sub(raw_buffer, 1, header_end - 1)
  local leftover = sub(raw_buffer, header_end + 4)

  local first_crlf = find(head, "\r\n", 1, true)
  if not first_crlf then return nil, "malformed HTTP response" end

  local status_line = sub(head, 1, first_crlf - 1)
  local status_code = match(status_line, "^HTTP/1%.1%s+(%d%d%d)")
  if status_code ~= "101" then
    return nil, "unexpected HTTP status: " .. tostring(status_line)
  end

  local headers = parse_headers(sub(head, first_crlf + 2))
  if not headers["upgrade"] or lower(headers["upgrade"]) ~= "websocket" then
    return nil, "missing or invalid Upgrade header"
  end
  if not has_token(headers["connection"], "upgrade") then
    return nil, "missing or invalid Connection header"
  end

  local expected_accept = M.compute_accept(expected_key)
  if headers["sec-websocket-accept"] ~= expected_accept then
    return nil, "Sec-WebSocket-Accept mismatch"
  end

  return true, headers, leftover
end

function M.parse_client_request(raw_buffer)
  local header_end = find(raw_buffer, "\r\n\r\n", 1, true)
  if not header_end then return nil, "incomplete" end

  local head = sub(raw_buffer, 1, header_end - 1)
  local leftover = sub(raw_buffer, header_end + 4)

  local first_crlf = find(head, "\r\n", 1, true)
  if not first_crlf then return nil, "malformed HTTP request" end

  local request_line = sub(head, 1, first_crlf - 1)
  local method, path, version = match(request_line, "^(%u+)%s+(%S+)%s+HTTP/(%d%.%d)$")
  if method ~= "GET" or version ~= "1.1" then
    return nil, "invalid WebSocket upgrade request line"
  end

  local headers = parse_headers(sub(head, first_crlf + 2))
  if not headers["host"] then return nil, "missing Host header" end
  if not headers["upgrade"] or lower(headers["upgrade"]) ~= "websocket" then
    return nil, "missing or invalid Upgrade header"
  end
  if not has_token(headers["connection"], "upgrade") then
    return nil, "missing or invalid Connection header"
  end
  if headers["sec-websocket-version"] ~= "13" then
    return nil, "unsupported Sec-WebSocket-Version (expected 13)"
  end
  if not headers["sec-websocket-key"] or #headers["sec-websocket-key"] == 0 then
    return nil, "missing Sec-WebSocket-Key header"
  end

  return {
    method = method,
    path = path,
    headers = headers,
    key = headers["sec-websocket-key"],
    protocol = headers["sec-websocket-protocol"],
  }, leftover
end

function M.build_server_response(sec_key, opts)
  opts = opts or {}
  local accept = M.compute_accept(sec_key)
  local lines = {
    "HTTP/1.1 101 Switching Protocols",
    "Upgrade: websocket",
    "Connection: Upgrade",
    format("Sec-WebSocket-Accept: %s", accept),
  }
  if opts.protocol then
    lines[#lines + 1] = format("Sec-WebSocket-Protocol: %s", tostring(opts.protocol))
  end
  if opts.headers then
    for k, v in pairs(opts.headers) do
      lines[#lines + 1] = format("%s: %s", k, tostring(v))
    end
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = ""
  return concat(lines, "\r\n")
end

return M
