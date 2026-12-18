local H = dofile("tests/rdbg/helpers.lua")

H.run(function()
  local J = H.load("rdbg.jsdebug")
  local cwd = vim.fn.getcwd()

  -- LazyVim typescript extra shape: cwd is still a placeholder, no outFiles.
  local pick = function() end
  local lazy = {
    type = "pwa-node",
    request = "launch",
    name = "Launch file",
    program = "${file}",
    cwd = "${workspaceFolder}",
    processId = pick,
    resolveSourceMapLocations = { "${workspaceFolder}/**", "!**/node_modules/**" },
  }
  local snapshot = vim.deepcopy(lazy)
  local got = J.enrich(lazy)
  H.eq(snapshot, lazy, "input not mutated")
  H.eq(cwd, got.__workspaceFolder, "placeholder cwd falls back to getcwd")
  H.eq({ cwd .. "/**/*.(m|c|)js", "!**/node_modules/**" }, got.outFiles, "default outFiles")
  H.eq(snapshot.resolveSourceMapLocations, got.resolveSourceMapLocations, "existing locations kept")
  H.eq(pick, got.processId, "functions preserved")

  -- Concrete absolute cwd (trailing slash trimmed) becomes the root.
  got = J.enrich({ type = "node", request = "attach", cwd = "/proj/app/" })
  H.eq("/proj/app", got.__workspaceFolder, "absolute cwd root")
  H.eq({ "/proj/app/**/*.(m|c|)js", "!**/node_modules/**" }, got.outFiles, "outFiles from cwd")
  H.eq({ "/proj/app/**", "!**/node_modules/**" }, got.resolveSourceMapLocations, "locations from cwd")

  -- No cwd: nvim's cwd. Explicit __workspaceFolder drives the defaults.
  H.eq(cwd, J.enrich({ type = "pwa-node", request = "launch" }).__workspaceFolder, "no cwd")
  got = J.enrich({ type = "pwa-node", __workspaceFolder = "/ws", cwd = "/ws/sub" })
  H.eq("/ws", got.__workspaceFolder, "explicit workspace kept")
  H.eq({ "/ws/**/*.(m|c|)js", "!**/node_modules/**" }, got.outFiles, "outFiles from explicit workspace")
  -- Unexpanded explicit workspace is kept as is; defaults use a concrete root.
  got = J.enrich({ type = "pwa-node", __workspaceFolder = "${workspaceFolder}", cwd = "/c" })
  H.eq("${workspaceFolder}", got.__workspaceFolder, "placeholder workspace kept")
  H.eq({ "/c/**", "!**/node_modules/**" }, got.resolveSourceMapLocations, "concrete defaults")

  -- Fully specified configs are returned untouched (same table).
  local full = { type = "pwa-node", __workspaceFolder = "/a", outFiles = {}, resolveSourceMapLocations = {} }
  assert(J.enrich(full) == full, "complete config passes through")

  -- Other adapters are never touched.
  for _, config in ipairs({ { type = "codelldb", cwd = "/x" }, { type = "pwa-chrome" }, { type = "python" } }) do
    assert(J.enrich(config) == config, "non-node config untouched: " .. config.type)
    H.eq(nil, config.__workspaceFolder, "no workspace for " .. config.type)
  end

  -- install/uninstall on dap.listeners.on_config, coexisting with other hooks.
  local other = function(c)
    return c
  end
  local dap = { listeners = { on_config = { other = other } } }
  local undo = J.install(dap)
  local hook = dap.listeners.on_config["rdbg.jsdebug"]
  assert(type(hook) == "function", "hook installed")
  H.eq(cwd, hook({ type = "pwa-node" }).__workspaceFolder, "hook enriches")
  undo()
  H.eq(nil, dap.listeners.on_config["rdbg.jsdebug"], "hook removed")
  H.eq(other, dap.listeners.on_config.other, "other hooks kept")
  -- Undo does not remove a replacement installed by someone else.
  J.install(dap)
  local replacement = function(c)
    return c
  end
  local undo2 = J.install(dap)
  dap.listeners.on_config["rdbg.jsdebug"] = replacement
  undo2()
  H.eq(replacement, dap.listeners.on_config["rdbg.jsdebug"], "foreign hook kept")
end)
