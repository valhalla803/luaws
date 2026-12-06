# luaws

**Modern pure-Lua WebSocket (RFC 6455) library with pluggable synchronous and asynchronous transports.**

Designed for standalone Lua environments (**Lua 5.2, 5.3, 5.4, and LuaJIT 2.1**) — including **Web Scraping (Chrome DevTools Protocol)**, **Neovim plugins**, **LÖVE2D games**, and real-time data streams — without requiring OpenResty/Nginx or C compilation for the protocol core.

---

## Why luaws?

- **Pure-Lua RFC 6455 Core:** Frame encoding/decoding, 7/16/64-bit lengths, masking, fragmentation, Ping/Pong, Close codes, HTTP/1.1 Upgrade handshake, Base64, and pure-Lua SHA-1 (RFC 3174) with zero C dependencies.
- **Cross-Version Bitwise Support:** Automatically uses LuaJIT `bit`, Lua 5.2 `bit32`, Lua 5.3+ native bitwise operators, or a pure-Lua 5.1 fallback.
- **Pluggable Transports:** Switch between blocking `luasocket` (+ optional `luasec` for TLS `wss`) and non-blocking `luv` (libuv) without changing your protocol code.
- **Built for Async Web Scraping:** Includes `luaws.AsyncClient` with `request_rpc()` (for Chrome DevTools Protocol / JSON-RPC) and `luaws.AsyncPool` with `max_concurrency` control.
- **CI Verified:** Tested automatically on GitHub Actions across Lua 5.2, 5.3, 5.4, and LuaJIT 2.1 with `busted`, `luacheck`, and real TCP examples.

---

## Architecture

![luaws Layered Architecture](docs/architecture.svg)

### Module Breakdown

| Module | Path | Responsibility |
| :--- | :--- | :--- |
| **`luaws`** | `src/luaws/init.lua` | Public entry point (`connect`, `Client`, `AsyncClient`, `AsyncPool`, `OPCODES`, `CLOSE_CODES`). |
| **`luaws.client`** | `src/luaws/client.lua` | Synchronous WebSocket client with fragmented message reassembly, auto-Pong, and event callbacks. |
| **`luaws.async`** | `src/luaws/async.lua` | Event-driven `AsyncClient`, `request_rpc()` for CDP/JSON-RPC, and concurrent `AsyncPool` scraper. |
| **`luaws.frame`** | `src/luaws/frame.lua` | Streaming RFC 6455 frame encoder/decoder with strict protocol validation. |
| **`luaws.handshake`** | `src/luaws/handshake.lua` | Client & server HTTP/1.1 Upgrade handshake, `Sec-WebSocket-Accept` verification, and URL parser. |
| **`luaws.utils`** | `src/luaws/utils.lua` | Cross-version 32-bit bitwise helpers, Base64 (RFC 4648), SHA-1 (RFC 3174), and CSPRNG bytes. |
| **`luaws.transport.luasocket`** | `src/luaws/transport/luasocket.lua` | Blocking TCP adapter using `luasocket` and optional `luasec` for TLS. |
| **`luaws.transport.luv`** | `src/luaws/transport/luv.lua` | Non-blocking async TCP adapter built on `luv` (libuv) with async DNS and timers. |

---

## Quick Start (Synchronous Client)

Requires `luasocket` (and `luasec` for TLS `wss` connections):

```lua
local luaws = require("luaws")

local ws = assert(luaws.connect("ws://127.0.0.1:8080/echo", {
  timeout = 5,
  on_open = function(headers)
    print("Handshake complete!", headers["sec-websocket-accept"])
  end,
}))

assert(ws:send_text("Hello from luaws!"))

local msg, opcode = assert(ws:receive())
print("Received:", msg, opcode)

ws:close(luaws.CLOSE_CODES.NORMAL, "done")
```

See the full runnable example in [`examples/basic_client.lua`](examples/basic_client.lua).

---

## Asynchronous Web Scraping (libuv + Chrome DevTools Protocol)

![luaws Async Web Scraping Flow](docs/async-scraping-flow.svg)

`luaws.AsyncPool` lets you scrape multiple WebSocket endpoints or Headless Chrome DevTools Protocol (CDP) tabs concurrently on a single `luv` event loop while enforcing `max_concurrency` to avoid overwhelming targets:

```lua
local uv = require("luv")
local luaws = require("luaws")

local pool = luaws.AsyncPool.new({
  max_concurrency = 2,
  client_opts = {
    uv = uv,
    -- Auto-detects cjson / dkjson, or pass custom json_encode / json_decode
  },
  on_target = function(ws, item, done)
    -- Send a Chrome DevTools Protocol JSON-RPC command and match reply by id
    ws:request_rpc("Runtime.evaluate", { expression = "document.title" }, function(res, err)
      ws:close()
      if err then
        return done(nil, err)
      end
      done(res.title)
    end)
  end,
  on_done = function(results)
    for i, entry in ipairs(results) do
      print(i, entry.meta.name, entry.result or entry.err)
    end
  end,
})

pool:add("ws://127.0.0.1:9222/devtools/page/home", { name = "home" })
pool:add("ws://127.0.0.1:9222/devtools/page/products", { name = "products" })
pool:add("ws://127.0.0.1:9222/devtools/page/pricing", { name = "pricing" })

pool:start()
uv.run("default")
```

See the full self-contained real-TCP example in [`examples/cdp_scraper.lua`](examples/cdp_scraper.lua).

---

## API Reference

### `luaws.Client` (Synchronous)

- `luaws.connect(url, opts)` — Creates a client, completes the handshake, and returns `ws, response_headers`.
- `ws:send_text(text, opts)` / `ws:send_binary(data, opts)` — Encodes and sends a masked RFC 6455 frame.
- `ws:ping(payload)` / `ws:pong(payload)` — Sends Ping or Pong control frames.
- `ws:receive()` — Reads the next complete message (automatically reassembling fragmented frames and replying `PONG` to incoming `PING` frames).
- `ws:close(code, reason)` — Sends a Close frame and closes the underlying transport.

### `luaws.AsyncClient` & `luaws.AsyncPool` (Asynchronous)

- `luaws.AsyncClient.new(url, opts)` — Creates a non-blocking client (`on_open`, `on_message`, `on_pong`, `on_close`, `on_error`).
- `ws:connect()` — Initiates async DNS resolution, TCP connect, and streaming HTTP/1.1 Upgrade.
- `ws:request_rpc(method, params, cb)` — Sends a JSON-RPC / CDP message with an auto-incrementing `id` and invokes `cb(result, err)` when the matching response arrives.
- `luaws.AsyncPool.new({ max_concurrency, client_opts, on_target, on_done })` — Manages a bounded queue of concurrent `AsyncClient` jobs.

---

## Running Tests & Examples

```bash
# Install test, lint, and async dependencies
luarocks install busted
luarocks install luacheck
luarocks install luv

# Static analysis & unit tests
luacheck src spec examples --globals loadstring
busted -v

# Run examples
eval "$(luarocks path --bin)"
LUA_PATH="src/?.lua;src/?/init.lua;$LUA_PATH" lua examples/basic_client.lua
LUA_PATH="src/?.lua;src/?/init.lua;$LUA_PATH" lua examples/cdp_scraper.lua
```

---

## License

MIT License — see [LICENSE](LICENSE) for details.
