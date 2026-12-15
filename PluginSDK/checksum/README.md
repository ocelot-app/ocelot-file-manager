# checksum — tier-B (external process) reference plugin

A plugin whose `manifest.json` says `"runtime": "process"` is launched by Ocelot
as a child process and talks JSON-RPC over stdin/stdout with LSP framing
(`Content-Length: N\r\n\r\n<json>`). Ocelot can kill it: a call that exceeds its
budget terminates the process; the next invocation relaunches it.

## Build and install (you do this, not Ocelot)

```bash
cd PluginSDK/checksum
swift build -c release
mkdir -p ~/Library/Application\ Support/OcelotFM/Plugins/checksum
cp manifest.json .build/release/checksum ~/Library/Application\ Support/OcelotFM/Plugins/checksum/
```

The executable must sit next to `manifest.json` and be named like `entry`
(`checksum`) with the executable bit set. Enable it in Settings ▸ Plugins; the
command "SHA-256 of Selection" appears under Extensions for 1–10 selected files
and replies with a toast.

## Protocol

Host → plugin requests: `initialize {hostAPIVersion, grantedPermissions}`,
`execute {command, context}`, `columnValues {column, paths, context}`,
`shutdown` (notification). Plugin → host (during a request, as notifications or
requests): `notify {title, body, level?}`, `log {level, message}`. Responses are
`{id, result, error?}`. stderr lines land in the plugin log. `main.swift` here
is the complete reference loop (~90 lines).
