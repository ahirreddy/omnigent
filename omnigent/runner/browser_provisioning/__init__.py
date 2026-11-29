"""Install what the remote agent browser needs on the runner machine, on demand.

The remote browser needs three things the machine may lack: the
``omnigent-browser-host`` bundle (CEF plus our host), an H.264 encoder
(``x264``, a separate system package we never ship), and Node.js for
``chrome-devtools-mcp``. Each installs once into Omnigent's data dir under a
file lock, verified against a pinned SHA-256, and becomes visible only when
complete. The runner, the MCP launcher and ``omnigent browser install`` share
this code.
"""
