-- luaws.transport.luasocket
-- Pluggable transport backend built on LuaSocket (and optional LuaSec for wss)

local M = {}
M.__index = M

function M.new(opts)
  opts = opts or {}
  return setmetatable({
    sock = nil,
    timeout = opts.timeout or 5,
    ssl_params = opts.ssl_params,
  }, M)
end

function M:connect(host, port, opts)
  opts = opts or {}
  local ok_socket, socket = pcall(require, "socket")
  if not ok_socket then
    return nil, "luasocket is required for luaws.transport.luasocket"
  end

  local sock, err = socket.tcp()
  if not sock then
    return nil, err
  end

  sock:settimeout(opts.timeout or self.timeout)

  local ok_conn, conn_err = sock:connect(host, port)
  if not ok_conn then
    sock:close()
    return nil, conn_err
  end

  if opts.tls then
    local ok_ssl, ssl = pcall(require, "ssl")
    if not ok_ssl then
      sock:close()
      return nil, "luasec is required for TLS (wss) connections"
    end

    local params = opts.ssl_params or self.ssl_params or {
      mode = "client",
      protocol = "any",
      options = { "all", "no_sslv2", "no_sslv3", "no_tlsv1" },
      verify = "none",
    }

    local wrapped, wrap_err = ssl.wrap(sock, params)
    if not wrapped then
      sock:close()
      return nil, wrap_err
    end

    if wrapped.sni then
      wrapped:sni(host)
    end

    local ok_hs, hs_err = wrapped:dohandshake()
    if not ok_hs then
      wrapped:close()
      return nil, hs_err
    end

    sock = wrapped
  end

  self.sock = sock
  return true
end

function M:send(data)
  if not self.sock then
    return nil, "not connected"
  end

  local total = #data
  local sent = 0
  while sent < total do
    local n, err, partial = self.sock:send(data, sent + 1)
    if not n then
      if partial and partial > sent then
        sent = partial
      else
        return nil, err
      end
    else
      sent = n
    end
  end

  return sent
end

function M:receive(pattern)
  if not self.sock then
    return nil, "not connected"
  end

  local chunk, err, partial = self.sock:receive(pattern or "*a")
  if chunk then
    return chunk
  end
  if partial and #partial > 0 then
    return partial, err
  end
  return nil, err
end

function M:settimeout(timeout)
  self.timeout = timeout
  if self.sock then
    self.sock:settimeout(timeout)
  end
end

function M:close()
  if self.sock then
    self.sock:close()
    self.sock = nil
  end
end

return M
