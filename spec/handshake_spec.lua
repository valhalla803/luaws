local handshake = require("luaws.handshake")
local utils = require("luaws.utils")

local function make_uri(scheme, rest)
  return scheme .. ":" .. "//" .. rest
end

describe("luaws.handshake and luaws.utils", function()
  it("computes the exact RFC 6455 Sec-WebSocket-Accept test vector", function()
    local key = "dGhlIHNhbXBsZSBub25jZQ=="
    local accept = handshake.compute_accept(key)
    assert.are.equal("s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", accept)
  end)

  it("encodes base64 strings per RFC 4648", function()
    assert.are.equal("", utils.base64_encode(""))
    assert.are.equal("Zg==", utils.base64_encode("f"))
    assert.are.equal("Zm8=", utils.base64_encode("fo"))
    assert.are.equal("Zm9v", utils.base64_encode("foo"))
    assert.are.equal("Zm9vYmFy", utils.base64_encode("foobar"))
  end)

  it("parses ws and wss URLs including ports, paths, and IPv6", function()
    local u1 = handshake.parse_url(make_uri("ws", "localhost/chat?room=1"))
    assert.are.equal("ws", u1.scheme)
    assert.is_false(u1.tls)
    assert.are.equal("localhost", u1.host)
    assert.are.equal(80, u1.port)
    assert.are.equal("/chat?room=1", u1.path)
    assert.are.equal("localhost", u1.host_header)

    local u2 = handshake.parse_url(make_uri("wss", "localhost:8443"))
    assert.are.equal("wss", u2.scheme)
    assert.is_true(u2.tls)
    assert.are.equal(8443, u2.port)
    assert.are.equal("/", u2.path)
    assert.are.equal("localhost:8443", u2.host_header)

    local u3 = handshake.parse_url(make_uri("ws", "[::1]:9000/ws"))
    assert.are.equal("[::1]", u3.host)
    assert.are.equal(9000, u3.port)
    assert.are.equal("/ws", u3.path)

    local bad, err = handshake.parse_url(make_uri("http", "localhost"))
    assert.is_nil(bad)
    assert.is_truthy(err)
  end)

  it("completes a full client-to-server and server-to-client handshake roundtrip", function()
    local req_str, key = handshake.build_client_request({
      host_header = "localhost",
      path = "/socket",
      protocols = { "chat", "superchat" },
      headers = { ["X-Custom"] = "luaws" },
    })

    local parsed, leftover_req = handshake.parse_client_request(req_str)
    assert.is_table(parsed)
    assert.are.equal("/socket", parsed.path)
    assert.are.equal(key, parsed.key)
    assert.are.equal("chat, superchat", parsed.protocol)
    assert.are.equal("luaws", parsed.headers["x-custom"])
    assert.are.equal("", leftover_req)

    local resp_str = handshake.build_server_response(parsed.key, { protocol = "chat" })
    local ok, headers, leftover_resp = handshake.validate_server_response(resp_str .. "EXTRA", key)
    assert.is_true(ok)
    assert.are.equal("chat", headers["sec-websocket-protocol"])
    assert.are.equal("EXTRA", leftover_resp)
  end)

  it("rejects mismatched Sec-WebSocket-Accept or non-101 HTTP responses", function()
    local bad_status = "HTTP/1.1 400 Bad Request\r\n\r\n"
    local ok1, err1 = handshake.validate_server_response(bad_status, "dGhlIHNhbXBsZSBub25jZQ==")
    assert.is_nil(ok1)
    assert.is_truthy(err1)

    local bad_accept = table.concat({
      "HTTP/1.1 101 Switching Protocols",
      "Upgrade: websocket",
      "Connection: Upgrade",
      "Sec-WebSocket-Accept: wrongacceptvalue=",
      "",
      "",
    }, "\r\n")
    local ok2, err2 = handshake.validate_server_response(bad_accept, "dGhlIHNhbXBsZSBub25jZQ==")
    assert.is_nil(ok2)
    assert.are.equal("Sec-WebSocket-Accept mismatch", err2)
  end)
end)
