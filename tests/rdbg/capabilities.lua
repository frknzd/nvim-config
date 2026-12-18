local H = dofile("tests/rdbg/helpers.lua")

H.run(function()
  local all = H.load("rdbg.types").views
  local policy = H.load("rdbg.capabilities")
  local session = {
    request = function()
      error("policy must not fetch scopes or variables")
    end,
  }
  local ctx = { session = session, session_id = 1, phase = "starting", capabilities = {} }
  local seen
  local function check(assembly, registers, label, overrides, scopes)
    local actual
    actual, seen = policy.defaults(ctx, seen, overrides, scopes)
    local expected = {
      assembly = assembly,
      registers = registers,
      memory = ctx.phase == "starting" or ctx.capabilities.supportsReadMemoryRequest == true,
    }
    H.eq(
      vim.tbl_filter(function(view)
        return expected[view] ~= false
      end, all),
      actual,
      label
    )
  end

  check(true, true, "initializing")
  ctx.capabilities.supportsDisassembleRequest = false
  check(true, true, "not initialized yet")
  ctx.phase, ctx.capabilities = "running", {}
  check(false, true, "initialized with omitted flag")
  ctx.phase = "paused"
  check(false, true, "stop before frame")
  ctx.frame = { id = 1, scopes = { { name = "Registers", presentationHint = "locals" } } }
  check(false, false, "hint takes precedence")
  ctx.frame = { id = 2 }
  check(false, false, "pending scopes retain absence")
  H.eq(false, seen.registers)
  local force = { assembly = true, registers = true }
  check(true, true, "explicit views", force)
  check(false, false, "reset removes overrides, not evidence")
  H.eq({ assembly = true, registers = true }, force)
  check(
    false,
    true,
    "cached scope metadata",
    nil,
    { { name = "CPU", presentationHint = "registers", expensive = true } }
  )
  ctx.frame.scopes = {}
  check(false, false, "successful empty list")
  ctx.phase, ctx.session = "disconnected", nil
  check(false, false, "retain final snapshot")

  ctx.session, ctx.phase, ctx.frame = {}, "starting", nil
  check(true, true, "new session even with reused numeric ID")
  H.eq(nil, seen.registers)
  ctx.phase, ctx.capabilities = "paused", { supportsDisassembleRequest = true }
  ctx.frame = { id = 1, instructionPointerReference = "0x101", scopes = { { name = "REGISTERS" } } }
  ctx.capabilities.supportsReadMemoryRequest = true
  check(true, true, "no source and name-only scope")
  H.eq(true, seen.registers)
  ctx.frame = { id = 2 }
  check(true, true, "retain positive observation")
  check(false, false, "explicit opt-out", { assembly = false, registers = false })
  check(true, true, "reset restores defaults")
  ctx.capabilities.supportsDisassembleRequest = false
  check(false, false, "updated capabilities and scopes", nil, {})
  ctx.session, ctx.session_id = session, 2
  check(false, true, "direct focus switch clears prior scopes")
end)
