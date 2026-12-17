local H = dofile("tests/rdbg/helpers.lua")
local origin = vim.api.nvim_get_current_win()
local tool
H.run(function()
  local types = H.load("rdbg.types")
  H.eq(10, #types.views)
  H.eq(nil, package.loaded.dap)
  vim.cmd("tabnew")
  tool = vim.api.nvim_get_current_win()
  vim.fn.mkdir(H.state, "p")

  local fake, mix = H.fake(), H.mix()
  local dap, s = fake.dap, fake:session()
  local seen = {}
  dap.listeners.on_session.test = function(old, current)
    assert(not old and current == s)
    table.insert(seen, "focus")
  end
  dap.set_session(s)
  assert(dap.session() == s)
  dap.listeners.after.event_stopped.test = function(session, body)
    assert(session == s and not session.current_frame)
    H.eq(7, body.threadId)
    table.insert(seen, "stop")
  end
  s.on_close.test = function()
    dap.listeners.after.event_stopped.test = nil
    table.insert(seen, "close")
  end
  local args = { threadId = 7 }
  fake:expect("stackTrace", args)
  fake:expect("disassemble")
  s:request("stackTrace", args, function(err, body, seq)
    assert(not err and seq == 1)
    table.insert(seen, body.stackFrames[1].name)
  end)
  s:request(
    "disassemble",
    { memoryReference = mix.stackTrace.stackFrames[1].instructionPointerReference },
    function(err, body)
      assert(not err and not body.instructions[1].location)
      H.eq(fake.log[2].args.memoryReference, body.instructions[2].address)
      table.insert(seen, "assembly")
    end
  )
  fake:reply(1, mix.stackTrace)
  fake:event(s, "stopped", mix.stopped)
  fake:reply(2, mix.disassemble)
  fake:deliver(2)
  fake:deliver(2)
  fake:deliver()
  s:close()
  fake:event(s, "stopped", mix.stopped)
  fake:deliver()
  H.eq({ "focus", "stop", "assembly", "mix", "close" }, seen)
end)
assert(not vim.api.nvim_win_is_valid(tool))
H.eq(origin, vim.api.nvim_get_current_win())
H.eq(0, vim.fn.isdirectory(H.state))
