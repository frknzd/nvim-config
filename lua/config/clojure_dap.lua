-- DAP adapter and launch/attach configurations for Clojure & ClojureScript.
--   - Browser ClojureScript (shadow-cljs / figwheel): pwa-chrome attach (:9222)
--   - Node ClojureScript (shadow-cljs): pwa-node attach (:9229)
--   - JVM Clojure: java JDWP attach (:5005, requires jdtls / java-debug-adapter)
local M = {}

local function js_debug_adapter()
  return {
    type = "server",
    host = "localhost",
    port = "${port}",
    executable = {
      command = "js-debug-adapter",
      args = { "${port}" },
    },
  }
end

local function append_unique(list, entry)
  for _, existing in ipairs(list) do
    if existing.name == entry.name then
      return
    end
  end
  list[#list + 1] = entry
end

function M.setup(dap)
  dap = dap or require("dap")

  for _, name in ipairs({ "pwa-node", "pwa-chrome" }) do
    if not dap.adapters[name] then
      dap.adapters[name] = js_debug_adapter()
    end
  end

  local js_fts = { "javascript", "typescript", "javascriptreact", "typescriptreact" }
  local ok, vscode = pcall(require, "dap.ext.vscode")
  if ok and vscode.type_to_filetypes then
    for _, kind in ipairs({ "pwa-node", "pwa-chrome" }) do
      local fts = vim.deepcopy(vscode.type_to_filetypes[kind] or {})
      for _, ft in ipairs({ "clojure", unpack(js_fts) }) do
        if not vim.tbl_contains(fts, ft) then
          fts[#fts + 1] = ft
        end
      end
      vscode.type_to_filetypes[kind] = fts
    end
  end

  local function chrome_attach(name)
    return {
      name = name,
      type = "pwa-chrome",
      request = "attach",
      port = 9222,
      webRoot = "${workspaceFolder}",
      sourceMaps = true,
      resolveSourceMapLocations = { "${workspaceFolder}/**", "!**/node_modules/**" },
    }
  end

  dap.configurations.clojure = dap.configurations.clojure or {}
  local configs = dap.configurations.clojure

  append_unique(configs, chrome_attach("ClojureScript: Attach to Chrome (:9222)"))
  append_unique(configs, {
    name = "ClojureScript: Attach to Node / shadow-cljs (:9229)",
    type = "pwa-node",
    request = "attach",
    port = 9229,
    cwd = "${workspaceFolder}",
    sourceMaps = true,
    skipFiles = { "<node_internals>/**" },
  })
  append_unique(configs, {
    name = "Clojure (JVM): Attach JDWP (:5005)",
    type = "java",
    request = "attach",
    hostName = "127.0.0.1",
    port = 5005,
  })

  for _, ft in ipairs(js_fts) do
    dap.configurations[ft] = dap.configurations[ft] or {}
    append_unique(dap.configurations[ft], chrome_attach("Attach to Chrome (:9222)"))
  end
end

return M
