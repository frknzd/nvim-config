local views = require("rdbg.types").views
local M = {}

-- Match variables.scope_for without reading any scope's variables.
local function has_registers(scopes)
  for _, scope in ipairs(scopes) do
    local hint = scope.presentationHint
    if hint == "registers" or (not hint and (scope.name or ""):lower() == "registers") then
      return true
    end
  end
  return false
end

-- Return ordered default tabs and the next observation. Pass the latter back
-- on refresh, clearing it on every 'session' change (including in-place restart).
-- Overrides are explicit boolean choices, never inferred from default placement.
-- scopes may supply a successful cached reply for this exact paused frame.
function M.defaults(ctx, previous, overrides, scopes)
  local seen = { session = ctx.session, session_id = ctx.session_id }
  if previous and previous.session_id == ctx.session_id and (not ctx.session or previous.session == ctx.session) then
    seen.assembly, seen.registers = previous.assembly, previous.registers
    seen.memory = previous.memory
  end

  -- Missing optional DAP flags mean unsupported only after initialization.
  -- Source-less frames still need assembly. Keep final snapshots unchanged.
  if ctx.phase == "running" or ctx.phase == "paused" then
    seen.assembly = ctx.capabilities.supportsDisassembleRequest == true
    seen.memory = ctx.capabilities.supportsReadMemoryRequest == true
  end
  if ctx.phase == "paused" and ctx.frame then
    scopes = ctx.frame.scopes or scopes
    if scopes then
      seen.registers = has_registers(scopes)
    end
  end

  local available = {}
  for _, view in ipairs(views) do
    local enabled = seen[view]
    if (view == "assembly" or view == "registers" or view == "memory") and overrides and overrides[view] ~= nil then
      enabled = overrides[view]
    end
    if enabled ~= false then
      available[#available + 1] = view
    end
  end
  return available, seen
end

return M
