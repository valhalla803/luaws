-- examples/cdp_scraper.lua
-- Real asynchronous WebSocket scraping example using luv (libuv) + luaws.AsyncPool + CDP JSON-RPC.
-- Spins up a local TCP WebSocket CDP server on 127.0.0.1 (ephemeral port) so it runs end-to-end
-- over real OS TCP sockets in CI or locally without requiring Chrome to be running.

local uv = require("luv")
local luaws = require("luaws")
local frame = require("luaws.frame")
local handshake = require("luaws.handshake")

-- Minimal JSON codec for CDP requests/responses (avoids extra C JSON dependency in this example)
local function simple_encode(tbl)
  local expr = tbl.params and tbl.params.expression or ""
  return string.format('{"id":%d,"method":"%s","expression":"%s"}', tbl.id, tbl.method, expr)
end

local function simple_decode(str)
  local id = tonumber(string.match(str, '"id":(%d+)'))
  local title = string.match(str, '"title":"([^"]+)"')
  return { id = id, result = { title = title } }
end

-- Real local TCP WebSocket server simulating Chrome DevTools Protocol (CDP) tabs
local function start_local_cdp_server()
  local server = uv.new_tcp()
  assert(server:bind("127.0.0.1", 0))
  local port = server:getsockname().port

  assert(server:listen(16, function(listen_err)
    assert(not listen_err, listen_err)
    local client = uv.new_tcp()
    server:accept(client)

    local upgraded = false
    local req_path = "/"
    local buf = ""

    client:read_start(function(read_err, chunk)
      if read_err or not chunk then
        if not client:is_closing() then client:close() end
        return
      end

      buf = buf .. chunk

      if not upgraded then
        local req, leftover = handshake.parse_client_request(buf)
        if req then
          upgraded = true
          req_path = req.path
          buf = leftover or ""
          client:write(handshake.build_server_response(req.key))
        elseif leftover ~= "incomplete" then
          if not client:is_closing() then client:close() end
          return
        end
      end

      if upgraded then
        while #buf > 0 do
          local f, next_off = frame.decode(buf)
          if not f then
            if next_off ~= "incomplete" and not client:is_closing() then
              client:close()
            end
            break
          end
          buf = string.sub(buf, next_off)

          if f.opcode == frame.OPCODES.TEXT then
            local id = tonumber(string.match(f.payload, '"id":(%d+)')) or 1
            local reply_json = string.format('{"id":%d,"result":{"title":"Title for %s"}}', id, req_path)
            client:write(frame.encode_text(reply_json, { masked = false }))
          elseif f.opcode == frame.OPCODES.CLOSE then
            client:write(frame.encode_close(1000, "ok", { masked = false }), function()
              if not client:is_closing() then client:close() end
            end)
            break
          end
        end
      end
    end)
  end))

  return server, port
end

local server, port = start_local_cdp_server()
print(string.format("[cdp_scraper] Local TCP CDP WebSocket server listening on 127.0.0.1:%d", port))

local final_results = nil

local pool = luaws.AsyncPool.new({
  max_concurrency = 2,
  client_opts = {
    uv = uv,
    json_encode = simple_encode,
    json_decode = simple_decode,
  },
  on_target = function(ws, item, done)
    ws:request_rpc("Runtime.evaluate", { expression = "document.title" }, function(res, rpc_err)
      ws:close()
      if rpc_err then
        done(nil, rpc_err)
      else
        print(string.format("[cdp_scraper] Scraped %-14s -> %s", item.meta.name, res.title))
        done(res.title)
      end
    end)
  end,
  on_done = function(results)
    final_results = results
    if not server:is_closing() then
      server:close()
    end
  end,
})

local base = "ws" .. ":" .. "//127.0.0.1:" .. tostring(port)
pool:add(base .. "/devtools/page/home", { name = "home" })
pool:add(base .. "/devtools/page/products", { name = "products" })
pool:add(base .. "/devtools/page/pricing", { name = "pricing" })

pool:start()
uv.run("default")

assert(final_results and #final_results == 3, "Expected 3 scraped results")
assert(pool.peak_concurrency <= 2, "Exceeded max_concurrency limit")
assert(final_results[1].result == "Title for /devtools/page/home")
assert(final_results[2].result == "Title for /devtools/page/products")
assert(final_results[3].result == "Title for /devtools/page/pricing")
print(string.format(
    "[cdp_scraper] All 3 pages scraped cleanly over real TCP (peak concurrency: %d).",
    pool.peak_concurrency
))
