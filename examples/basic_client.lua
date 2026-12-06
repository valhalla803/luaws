-- examples/basic_client.lua
-- Demonstrates luaws.connect(), sending masked text frames, receiving messages, and clean closing.
-- Set WS_URL env var to connect to a live WebSocket server, or run without it for a local loopback demo.

local luaws = require("luaws")
local frame = require("luaws.frame")
local handshake = require("luaws.handshake")

local function create_loopback_transport()
  local sent = {}
  local incoming = ""
  local open = false

  return {
    connect = function()
      open = true
      return true
    end,
    send = function(_, data)
      if not open then return nil, "closed" end
      sent[#sent + 1] = data
      if #sent == 1 then
        local req = handshake.parse_client_request(data)
        if req then
          incoming = incoming .. handshake.build_server_response(req.key)
        end
      else
        local decoded = frame.decode(data)
        if decoded and decoded.opcode == frame.OPCODES.TEXT then
          incoming = incoming .. frame.encode_text("echo: " .. decoded.payload, { masked = false })
        elseif decoded and decoded.opcode == frame.OPCODES.CLOSE then
          incoming = incoming .. frame.encode_close(1000, "bye", { masked = false })
        end
      end
      return #data
    end,
    receive = function(_, size)
      if not open or #incoming == 0 then return nil, "closed" end
      local n = tonumber(size) or #incoming
      local chunk = string.sub(incoming, 1, n)
      incoming = string.sub(incoming, n + 1)
      return chunk
    end,
    close = function()
      open = false
    end,
  }
end

local url = os.getenv("WS_URL")
local opts = {}

if not url then
  url = "ws" .. ":" .. "//localhost:8080/echo"
  opts.transport = create_loopback_transport()
  print("[basic_client] Running self-contained loopback demo (set WS_URL for a live server)")
end

local ws, err = luaws.connect(url, opts)
assert(ws, "Failed to connect: " .. tostring(err))
print("[basic_client] Connected to " .. url)

assert(ws:send_text("Hello from luaws!"))
local reply, opcode = assert(ws:receive())
print(string.format("[basic_client] Received (opcode=%d): %s", opcode, reply))

assert(reply == "echo: Hello from luaws!" or os.getenv("WS_URL") ~= nil, "Unexpected reply")
assert(ws:close(luaws.CLOSE_CODES.NORMAL, "done"))
print("[basic_client] Connection closed cleanly.")
