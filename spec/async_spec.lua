local luaws = require("luaws")
local frame = require("luaws.frame")
local handshake = require("luaws.handshake")
local luv_transport = require("luaws.transport.luv")

local function make_uri(scheme, rest)
  return scheme .. ":" .. "//" .. rest
end

local function create_mock_uv()
  local state = {
    written = {},
    read_cb = nil,
    closed = false,
  }

  local uv = {}

  function uv.new_timer()
    local closing = false
    return {
      start = function() end,
      stop = function() end,
      is_closing = function() return closing end,
      close = function() closing = true end,
    }
  end

  function uv.getaddrinfo(host, port, _, cb)
    cb(nil, { { addr = host == "localhost" and "127.0.0.1" or host, port = tonumber(port) } })
  end

  function uv.new_tcp()
    local closing = false
    return {
      connect = function(_, _, _, cb)
        cb(nil)
      end,
      read_start = function(_, cb)
        state.read_cb = cb
      end,
      read_stop = function()
        state.read_cb = nil
      end,
      write = function(_, data, cb)
        state.written[#state.written + 1] = data
        if cb then cb(nil) end
        -- Auto-respond to WebSocket handshake on first write
        if #state.written == 1 then
          local req = handshake.parse_client_request(data)
          if req and state.read_cb then
            state.read_cb(nil, handshake.build_server_response(req.key))
          end
        end
      end,
      is_closing = function() return closing end,
      close = function()
        closing = true
        state.closed = true
      end,
    }
  end

  function uv.run()
    return true
  end

  function state.push_server_bytes(bytes)
    if state.read_cb then
      state.read_cb(nil, bytes)
    end
  end

  return uv, state
end

describe("luaws.transport.luv and luaws.async", function()
  it("connects via luv transport, completes async handshake, and handles CDP JSON-RPC", function()
    local uv, uv_state = create_mock_uv()

    -- Minimal mock JSON codec for deterministic CDP request/response testing
    local function mock_encode(tbl)
      return string.format('{"id":%d,"method":"%s"}', tbl.id, tbl.method)
    end
    local function mock_decode(str)
      local id = tonumber(string.match(str, '"id":(%d+)'))
      local title = string.match(str, '"title":"([^"]+)"')
      return { id = id, result = { title = title } }
    end

    local opened = false
    local rpc_result = nil

    local ws = luaws.AsyncClient.new(make_uri("ws", "localhost:9222/devtools/page/1"), {
      uv = uv,
      json_encode = mock_encode,
      json_decode = mock_decode,
      on_open = function()
        opened = true
      end,
    })

    ws:connect()
    assert.is_true(opened)
    assert.are.equal("OPEN", ws.state)

    ws:request_rpc("Runtime.evaluate", { expression = "document.title" }, function(res)
      rpc_result = res
    end)

    -- Verify masked CDP JSON-RPC request frame was sent
    local sent_frame = frame.decode(uv_state.written[2])
    assert.is_true(sent_frame.masked)
    assert.are.equal('{"id":1,"method":"Runtime.evaluate"}', sent_frame.payload)

    -- Simulate headless Chrome CDP response arriving asynchronously
    local server_reply = frame.encode_text('{"id":1,"result":{"title":"Scraped Page"}}', { masked = false })
    uv_state.push_server_bytes(server_reply)

    assert.is_table(rpc_result)
    assert.are.equal("Scraped Page", rpc_result.title)

    ws:close()
    assert.are.equal("CLOSED", ws.state)
    assert.is_true(uv_state.closed)
  end)

  it("scrapes multiple endpoints concurrently in AsyncPool respecting max_concurrency", function()
    local pending_finishers = {}
    local all_results = nil

    local pool = luaws.AsyncPool.new({
      max_concurrency = 2,
      transport_factory = function()
        local uv = create_mock_uv()
        return luv_transport.new({ uv = uv })
      end,
      on_target = function(client, item, done)
        pending_finishers[#pending_finishers + 1] = function()
          client:close()
          done("scraped:" .. item.meta.page)
        end
      end,
      on_done = function(results)
        all_results = results
      end,
    })

    pool:add(make_uri("ws", "localhost:9222/page/1"), { page = "home" })
    pool:add(make_uri("ws", "localhost:9222/page/2"), { page = "pricing" })
    pool:add(make_uri("ws", "localhost:9222/page/3"), { page = "docs" })

    pool:start()

    -- Only 2 targets should be active simultaneously due to max_concurrency = 2
    assert.are.equal(2, pool.peak_concurrency)
    assert.are.equal(2, #pending_finishers)

    -- Complete targets one by one and confirm the 3rd starts automatically
    pending_finishers[1]()
    assert.are.equal(3, #pending_finishers)
    pending_finishers[2]()
    pending_finishers[3]()

    assert.is_table(all_results)
    assert.are.equal("scraped:home", all_results[1].result)
    assert.are.equal("scraped:pricing", all_results[2].result)
    assert.are.equal("scraped:docs", all_results[3].result)
  end)
end)
