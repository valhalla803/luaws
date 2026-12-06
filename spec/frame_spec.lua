local frame = require("luaws.frame")

describe("luaws.frame", function()
  it("encodes and decodes an unmasked text frame", function()
    local raw = frame.encode_text("Hello, LuaWS!", { masked = false })
    assert.is_string(raw)

    local decoded, next_offset = frame.decode(raw)
    assert.is_table(decoded)
    assert.is_true(decoded.fin)
    assert.is_false(decoded.masked)
    assert.are.equal(frame.OPCODES.TEXT, decoded.opcode)
    assert.are.equal("Hello, LuaWS!", decoded.payload)
    assert.are.equal(#raw + 1, next_offset)
  end)

  it("encodes and decodes a masked text frame with deterministic key", function()
    local key = "\x37\xfa\x21\x3d"
    local raw = frame.encode_text("Hello", { masked = true, mask_key = key })
    assert.is_string(raw)

    local decoded, next_offset = frame.decode(raw)
    assert.is_table(decoded)
    assert.is_true(decoded.masked)
    assert.are.equal("Hello", decoded.payload)
    assert.are.equal(#raw + 1, next_offset)
  end)

  it("encodes and decodes 16-bit extended payload length (>= 126 bytes)", function()
    local payload = string.rep("A", 300)
    local raw = frame.encode_binary(payload, { masked = false })

    local decoded, next_offset = frame.decode(raw)
    assert.is_table(decoded)
    assert.are.equal(frame.OPCODES.BINARY, decoded.opcode)
    assert.are.equal(payload, decoded.payload)
    assert.are.equal(#raw + 1, next_offset)
  end)

  it("encodes and decodes 64-bit extended payload length (> 65535 bytes)", function()
    local payload = string.rep("B", 70000)
    local raw = frame.encode_binary(payload, { masked = false })

    local decoded, next_offset = frame.decode(raw)
    assert.is_table(decoded)
    assert.are.equal(payload, decoded.payload)
    assert.are.equal(#raw + 1, next_offset)
  end)

  it("handles streaming partial buffers cleanly", function()
    local raw = frame.encode_text("Streaming test", { masked = true })
    local partial = string.sub(raw, 1, 4)

    local decoded, err = frame.decode(partial)
    assert.is_nil(decoded)
    assert.are.equal("incomplete", err)
  end)

  it("decodes multiple back-to-back frames from one buffer", function()
    local f1 = frame.encode_text("first", { masked = false })
    local f2 = frame.encode_text("second", { masked = false })
    local combined = f1 .. f2

    local d1, off1 = frame.decode(combined, 1)
    assert.are.equal("first", d1.payload)

    local d2, off2 = frame.decode(combined, off1)
    assert.are.equal("second", d2.payload)
    assert.are.equal(#combined + 1, off2)
  end)

  it("encodes and decodes ping, pong, and close control frames", function()
    local ping_raw = frame.encode_ping("hb", { masked = false })
    local ping = frame.decode(ping_raw)
    assert.are.equal(frame.OPCODES.PING, ping.opcode)
    assert.are.equal("hb", ping.payload)

    local pong_raw = frame.encode_pong("hb", { masked = false })
    local pong = frame.decode(pong_raw)
    assert.are.equal(frame.OPCODES.PONG, pong.opcode)
    assert.are.equal("hb", pong.payload)

    local close_raw = frame.encode_close(frame.CLOSE_CODES.NORMAL, "bye", { masked = false })
    local close_f = frame.decode(close_raw)
    assert.are.equal(frame.OPCODES.CLOSE, close_f.opcode)

    local code, reason = frame.decode_close(close_f.payload)
    assert.are.equal(1000, code)
    assert.are.equal("bye", reason)
  end)

  it("rejects fragmented control frames and oversized control payloads", function()
    local raw1, err1 = frame.encode("hi", frame.OPCODES.PING, { fin = false })
    assert.is_nil(raw1)
    assert.is_truthy(err1)

    local raw2, err2 = frame.encode(string.rep("x", 126), frame.OPCODES.PING)
    assert.is_nil(raw2)
    assert.is_truthy(err2)
  end)
end)
