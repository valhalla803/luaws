-- luaws.transport.luv
-- Non-blocking asynchronous TCP transport built on luv (libuv) / Neovim vim.uv

local M = {}
M.__index = M

local function resolve_uv(custom_uv)
  if custom_uv then
    return custom_uv
  end
  local ok, luv = pcall(require, "luv")
  if ok and luv then
    return luv
  end
  return nil, "luv (libuv) is required for luaws.transport.luv"
end

function M.new(opts)
  opts = opts or {}
  local uv, err = resolve_uv(opts.uv)
  if not uv then
    return nil, err
  end

  return setmetatable({
    uv = uv,
    tcp = nil,
    timeout_ms = opts.timeout_ms or 5000,
    closed = false,
  }, M)
end

local function safe_close(handle)
  if handle and not handle:is_closing() then
    handle:close()
  end
end

function M:connect_async(host, port, opts, cb)
  opts = opts or {}
  if opts.tls then
    return cb(nil, "TLS (wss) is not yet built into pure luv transport; use a local proxy or ws endpoint")
  end

  local uv = self.uv
  local finished = false
  local timer = nil

  local function finish(ok, err)
    if finished then
      return
    end
    finished = true
    if timer then
      timer:stop()
      safe_close(timer)
      timer = nil
    end
    if not ok then
      safe_close(self.tcp)
      self.tcp = nil
    end
    cb(ok, err)
  end

  local timeout_ms = opts.timeout_ms or self.timeout_ms
  if timeout_ms and timeout_ms > 0 and uv.new_timer then
    timer = uv.new_timer()
    timer:start(timeout_ms, 0, function()
      finish(nil, "connect timeout")
    end)
  end

  local function connect_ip(ip, target_port)
    local tcp = uv.new_tcp()
    self.tcp = tcp
    self.closed = false
    tcp:connect(ip, target_port, function(conn_err)
      if conn_err then
        return finish(nil, conn_err)
      end
      finish(true)
    end)
  end

  local clean_host = host
  if string.sub(host, 1, 1) == "[" and string.sub(host, -1) == "]" then
    clean_host = string.sub(host, 2, -2)
  end

  if uv.getaddrinfo then
    uv.getaddrinfo(clean_host, tostring(port), { socktype = "stream" }, function(dns_err, res)
      if finished then
        return
      end
      if dns_err or not res or #res == 0 then
        return finish(nil, dns_err or "DNS resolution failed")
      end
      connect_ip(res[1].addr, res[1].port or port)
    end)
  else
    connect_ip(clean_host, port)
  end
end

function M:read_start(on_data, on_eof)
  if not self.tcp then
    return nil, "not connected"
  end

  self.tcp:read_start(function(err, chunk)
    if err then
      self:close()
      if on_eof then
        on_eof(err)
      end
      return
    end
    if chunk then
      if on_data then
        on_data(chunk)
      end
    else
      self:close()
      if on_eof then
        on_eof("closed")
      end
    end
  end)

  return true
end

function M:send(data, cb)
  if not self.tcp or self.closed then
    if cb then cb(nil, "not connected") end
    return nil, "not connected"
  end

  self.tcp:write(data, function(err)
    if cb then
      if err then
        cb(nil, err)
      else
        cb(#data)
      end
    end
  end)
  return #data
end

function M:set_timeout(delay_ms, cb)
  local timer = self.uv.new_timer()
  timer:start(delay_ms, 0, function()
    timer:stop()
    safe_close(timer)
    cb()
  end)
  return timer
end

function M:close()
  self.closed = true
  if self.tcp then
    if self.tcp.read_stop then
      pcall(self.tcp.read_stop, self.tcp)
    end
    safe_close(self.tcp)
    self.tcp = nil
  end
end

function M.run(mode, custom_uv)
  local uv, err = resolve_uv(custom_uv)
  if not uv then
    return nil, err
  end
  return uv.run(mode or "default")
end

return M
