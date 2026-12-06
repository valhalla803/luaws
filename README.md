# luaws

Modern pure-Lua WebSocket (RFC 6455) library with pluggable transports.

## Project Structure

```
luaws/
├── docs/                  # Documentation
├── examples/              # Usage examples
├── spec/                  # Busted test suite
├── src/
│   └── luaws/             # Core library modules (init, client, server, frame, handshake, utils)
│       └── transport/     # Pluggable transport implementations
├── .busted                # Busted test runner configuration
├── .gitignore             # Git ignore rules for Lua / LuaRocks
├── .luacheckrc            # Luacheck linter configuration (Lua 5.4 + busted)
├── LICENSE                # MIT License
├── README.md              # Project overview and structure
└── luaws-scm-1.rockspec   # LuaRocks package specification
```

## License

MIT License. See [LICENSE](LICENSE) for details.
