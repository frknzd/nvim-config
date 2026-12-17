local H = dofile("tests/rdbg-live/harness.lua")

H.run(function(t)
  local session = t:launch()
  local frame = session.current_frame
  local pc = assert(frame.instructionPointerReference, "Missing PC")
  assert(frame.name:find("calculate", 1, true))
  local locals = {}
  H.wait("Rust locals", function()
    for _, scope in ipairs(frame.scopes or {}) do
      for _, var in ipairs(scope.variables or {}) do
        locals[var.name] = var
      end
    end
    return locals.total and locals.delta and locals.record
  end)
  assert(locals.total.value == "40" and locals.delta.value == "2")
  assert(locals.record.variablesReference > 0)
  print(("calculate:%d PC=%s total=40 delta=2"):format(frame.line, pc))

  if vim.env.RDBG_FORCE_FAILURE then
    error("Forced failure at breakpoint in " .. t.dir)
  end
  for i = 1, 16 do
    local line = t:line(("STEP %02d"):format(i))
    t.dap.step_over()
    H.wait("step to line " .. line, function()
      local next_frame = session.current_frame
      return next_frame and next_frame.line == line and next_frame.source.path == t.source
    end)
  end
  local last = session.current_frame
  assert(last.instructionPointerReference and last.instructionPointerReference ~= pc)
  t.dap.continue()
  H.wait("fixture exit", function()
    return session.closed and t.exit_code ~= nil
  end)
  assert(t.exit_code == 0, "Unexpected exit: " .. t.exit_code)
end)
print("rdbg-live: 16 steps, exit 0, cleaned up")
