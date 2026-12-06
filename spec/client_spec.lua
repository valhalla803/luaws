local luaws = require("luaws")
local frame = require("luaws.frame")
local handshake = require("luaws.handshake")

local function make_uri(scheme, rest)
  return scheme .. ":" .. "//" .. rest
end

local function create_mock_transport(extra_incoming)
  local sent_chunks = {}
  local incoming = ""
  local connected = false
  local closed = false

  return {
    sent = sent_chunks,
    is_closed = function() return closed end,
    connect = function(_, _, _)
      connected = true
      return true
    end,
    send = function(_, data)
      if not connected or closed then
        return nil, "closed"
      end
      sent_chunks[#sent_chunks + 1] = data
      -- Auto-respond to HTTP Upgrade handshake on first send
      if #sent_chunks == 1 then
        local req = handshake.parse_client_request(data)
        if req then
          incoming = handshake.build_server_response(req.key) .. (extra_incoming or "")
        end
      end
      return #data
    end,
    receive = function(_, size)
      if not connected or closed or #incoming == 0 then
        return nil, "closed"
      end
      local n = tonumber(size) or #incoming
      local chunk = string.sub(incoming, 1, n)
      incoming = string.sub(incoming, n + 1)
      return chunk
    end,
    close = function()
      closed = true
    end,
  }
end

describe("luaws.client", function()
  it("connects via luaws.connect, sends masked text, and receives messages", function()
    local server_msg = frame.encode_text("welcome!", { masked = false })
    local mock = create_mock_transport(server_msg)

    local opened = false
    local ws, headers = luaws.connect(make_uri("ws", "localhost:8080/chat"), {
      transport = mock,
      on_open = function() opened = true end,
    })

    assert.is_table(ws)
    assert.is_table(headers)
    assert.is_true(opened)
    assert.are.equal("OPEN", ws.state)

    local msg, opcode = ws:receive()
    assert.are.equal("welcome!", msg)
    assert.are.equal(luaws.OPCODES.TEXT, opcode)

    local sent_bytes = ws:send_text("hello server")
    assert.is_number(sent_bytes)

    local decoded = frame.decode(mock.sent[2])
    assert.is_true(decoded.masked)
    assert.are.equal("hello server", decoded.payload)
  end)

  it("reassembles fragmented messages across continuation frames", function()
    local part1 = frame.encode("Hello, ", frame.OPCODES.TEXT, { fin = false, masked = false })
    local part2 = frame.encode("world!", frame.OPCODES.CONTINUATION, { fin = true, masked = false })
    local mock = create_mock_transport(part1 .. part2)

    local ws = luaws.connect(make_uri("ws", "localhost/frag"), { transport = mock })
    local msg, opcode = ws:receive()
    assert.are.equal("Hello, world!", msg)
    assert.are.equal(luaws.OPCODES.TEXT, opcode)
  end)

  it("auto-replies PONG to incoming PING and handles server CLOSE cleanly", function()
    local ping_f = frame.encode_ping("keepalive", { masked = false })
    local data_f = frame.encode_text("after-ping", { masked = false })
    local close_f = frame.encode_close(1000, "done", { masked = false })
    local mock = create_mock_transport(ping_f .. data_f .. close_f)

    local closed_code, closed_reason
    local ws = luaws.connect(make_uri("ws", "localhost/ctrl"), {
      transport = mock,
      on_close = function(c, r)
        closed_code = c
        closed_reason = r
      end,
    })

    local msg = ws:receive()
    assert.are.equal("after-ping", msg)

    -- Verify PONG frame was sent automatically
    local pong_decoded = frame.decode(mock.sent[2])
    assert.are.equal(frame.OPCODES.PONG, pong_decoded.opcode)
    assert.are.equal("keepalive", pong_decoded.payload)

    -- Next receive processes server CLOSE frame
    local nil_msg, err, code, reason = ws:receive()
    assert.is_nil(nil_msg)
    assert.are.equal("closed", err)
    assert.are.equal(1000, code)
    assert.are.equal("done", reason)
    assert.are.equal(1000, closed_code)
    assert.are.equal("done", closed_reason)
    assert.are.equal("CLOSED", ws.state)
  end)
end)
