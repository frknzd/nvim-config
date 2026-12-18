-- js-debug (pwa-node) launch/attach config enrichment, installed as an nvim-dap
-- on_config listener. dapDebugServer.js resets rootPath unless the config
-- carries __workspaceFolder (VS Code injects it); without it outFiles is empty,
-- breakpoint prediction finds no source maps and a breakpoint set in a .ts file
-- before launch never binds. Existing keys are never overwritten.
local M = {}
local key = "rdbg.jsdebug"

M.types = { ["pwa-node"] = true, node = true }

-- Concrete project root: an absolute, already-expanded cwd, else nvim's cwd
-- (what nvim-dap expands ${workspaceFolder} to). on_config listener order is
-- unspecified, so placeholders may still be unexpanded here.
local function root(config)
  local cwd = config.cwd
  if type(cwd) == "string" and cwd:sub(1, 1) == "/" and not cwd:find("${", 1, true) then
    return (cwd:gsub("(.)/+$", "%1"))
  end
  return vim.fn.getcwd()
end

function M.enrich(config)
  if type(config) ~= "table" or not M.types[config.type] then
    return config
  end
  if config.__workspaceFolder and config.outFiles and config.resolveSourceMapLocations then
    return config
  end
  local out = vim.deepcopy(config)
  local given = out.__workspaceFolder
  local dir = type(given) == "string" and not given:find("${", 1, true) and given or root(out)
  out.__workspaceFolder = given or dir
  if out.outFiles == nil then
    out.outFiles = { dir .. "/**/*.(m|c|)js", "!**/node_modules/**" }
  end
  if out.resolveSourceMapLocations == nil then
    out.resolveSourceMapLocations = { dir .. "/**", "!**/node_modules/**" }
  end
  return out
end

-- Register on dap.listeners.on_config; returns an uninstall function.
function M.install(dap)
  dap = dap or require("dap")
  local listeners = dap.listeners.on_config
  local fn = M.enrich
  listeners[key] = fn
  return function()
    if listeners[key] == fn then
      listeners[key] = nil
    end
  end
end

return M
