package = "luaws"
version = "scm-1"
source = {
  url = "git+https://github.com/valhalla803/luaws"
}
description = {
  summary = "Modern pure-Lua WebSocket (RFC 6455) library with pluggable transports",
  homepage = "https://github.com/valhalla803/luaws",
  license = "MIT"
}
dependencies = {
  "lua >= 5.4"
}
build = {
  type = "builtin",
  modules = {
    ["luaws"] = "src/luaws/init.lua",
    ["luaws.init"] = "src/luaws/init.lua",
    ["luaws.client"] = "src/luaws/client.lua",
    ["luaws.server"] = "src/luaws/server.lua",
    ["luaws.frame"] = "src/luaws/frame.lua",
    ["luaws.handshake"] = "src/luaws/handshake.lua",
    ["luaws.utils"] = "src/luaws/utils.lua",
    ["luaws.transport"] = "src/luaws/transport/init.lua"
  }
}
