local H = dofile("tests/rdbg/helpers.lua")
H.run(function()
  local Session = H.load("rdbg.session")
  local Variables = H.load("rdbg.variables")
  local api = vim.api
  local fake, mix = H.fake(), H.mix()
  local dap = fake:session()
  fake.dap.set_session(dap)
  local session = Session.new({ dap = fake.dap })
  dap.stopped_thread_id = 7
  dap.capabilities.supportsSetVariable = true
  local function stop(frames)
    dap.threads[7] = { stopped = true, frames = frames }
    dap.current_frame = frames[1]
    session:stop(mix.stopped, dap.seq)
  end
  local function reply(body, err, index)
    fake:reply(index or #fake.log, body, err)
    fake:deliver()
    local done
    vim.schedule(function()
      done = true
    end)
    H.wait(function()
      return done
    end)
    assert(not fake.failure, fake.failure)
  end
  local function expect(ref, start)
    fake:expect("variables", { variablesReference = ref, start = start, count = start and 2 })
  end
  local shared, writes, refreshes = {}, 0, 0
  local function panel(id, load)
    return Variables.new({
      id = id,
      session = session,
      provider = shared,
      page_size = 2,
      limit = 12,
      load = load,
      refresh = function()
        refreshes = refreshes + 1
      end,
      on_write = function()
        writes = writes + 1
      end,
    })
  end
  local function render(p)
    p:render(session:context())
    assert(not fake.failure, fake.failure)
  end
  local prompt, answer
  local original_input = vim.ui.input
  vim.ui.input = function(opts, cb)
    prompt, answer = opts, cb
  end
  local locals, registers = panel("locals"), panel("registers")
  local win = api.nvim_get_current_win()
  local frames = mix.stackTrace.stackFrames
  stop(frames)
  locals:attach(win)
  fake:expect("scopes", { frameId = 11 })
  render(locals)
  render(locals)
  H.eq(1, #fake.log)
  table.insert(mix.scopes.scopes, 1, { name = "Local", variablesReference = 99 })
  table.insert(mix.scopes.scopes, { name = "Global", variablesReference = 100 })
  expect(21)
  reply(mix.scopes)
  reply(mix.variables[21])
  render(locals)
  H.eq("x", locals:row(2).node.name)
  H.eq(2, #fake.log, "no eager subtrees, globals, static or registers")
  expect(31)
  assert(locals:expand(locals:row(3)))
  render(locals)
  assert(locals:collapse(locals:row(3)))
  reply(mix.variables[31])
  render(locals)
  H.eq(nil, locals:row(4))
  assert(locals:expand(locals:row(3)))
  H.eq("left", locals:row(4).node.name)
  H.eq(3, #fake.log, "reuse collapsed children")
  vim.cmd("split")
  local second = api.nvim_get_current_win()
  registers:attach(second)
  expect(22)
  render(registers)
  reply(mix.variables[22])
  render(registers)
  H.eq("rip", registers:row(2).node.name)
  local regbuf = api.nvim_win_get_buf(second)
  H.eq(" ▾ Registers", api.nvim_buf_get_lines(regbuf, 0, 1, false)[1], "flat adapters get one group")
  local rip = registers:row_at(2, 40)
  H.eq(registers:row(2), rip, "single cell under any column")
  assert(registers:yank(rip))
  H.eq(rip.node.value, vim.fn.getreg('"'))
  assert(registers:can_set(rip))

  assert(locals:set(locals:row(4)))
  H.eq("7", prompt.default)
  answer(nil)
  assert(locals:set(locals:row(4)))
  answer("  ")
  assert(locals:set(locals:row(4)))
  session:running()
  answer("8")
  render(locals)
  H.eq("7", locals:row(4).node.value, "stale snapshot")
  assert(not locals:set(locals:row(4)))
  H.eq(4, #fake.log, "cancel/blank/resume do not write")

  -- Native scopes + variables from nvim-dap, recycled frame id, new refs.
  local vars = vim.deepcopy(mix.variables[21].variables)
  vars[1].value, vars[2].variablesReference = "43", 51
  vars[1].presentationHint = { attributes = { "readOnly" } }
  frames[1].scopes = { { name = "Local", variablesReference = 41, variables = vars } }
  stop(frames)
  expect(51)
  render(locals)
  render(registers)
  assert(api.nvim_buf_get_lines(api.nvim_win_get_buf(second), 0, 1, false)[1]:find("Registers unavailable"))
  assert(locals:row(2).changed)
  local allowed, why = locals:set(locals:row(2))
  assert(not allowed and why:find("read%-only"))
  reply(mix.variables[31])
  render(locals)
  local function write()
    fake:expect("setVariable", { variablesReference = 51, name = "left", value = "9" })
    assert(locals:set(locals:row(4)))
    answer("9")
  end
  write()
  reply(nil, { message = "Bad input" })
  render(locals)
  H.eq("Bad input", locals:row(4).node.error)
  H.eq(0, writes)
  H.eq(6, #fake.log)

  local evaluations = 0
  local watch = panel("watch", function(ctx, request, publish)
    evaluations = evaluations + 1
    request("evaluate", { expression = "pair", frameId = ctx.frame.id, context = "watch" }, function(_, result)
      publish({ Variables.node("pair", result) })
    end)
  end)
  local function evaluate()
    fake:expect("evaluate", { expression = "pair", frameId = 11, context = "watch" })
    render(watch)
    reply({ result = "Pair", variablesReference = 71 })
    render(watch)
  end
  registers:detach()
  watch:attach(second)
  evaluate()
  allowed, why = watch:set(watch:row(2))
  assert(not allowed and why:find("setExpression"))
  write()
  reply({ value = "9" })
  H.eq(1, writes)
  expect(41)
  render(locals)
  reply({ variables = vars })
  expect(51)
  render(locals)
  reply({ variables = { { name = "left", value = "9" } } })
  render(locals)
  H.eq("9", locals:row(4).node.value)
  evaluate()
  H.eq(2, evaluations, "successful write invalidates visible watches")
  assert(locals:set(locals:row(4)))
  assert(session:select_frame(7, frames[2]))
  answer("12")
  H.eq(11, #fake.log, "selection changed during prompt")

  -- A recursive activation at the same source must not inherit diff markers.
  local recursive = vim.deepcopy(frames[1])
  recursive.id = 71
  recursive.scopes[1].variables[1].value = "44"
  recursive.scopes[1].variables[2].variablesReference = 0
  dap.capabilities.supportsVariablePaging = true
  dap.capabilities.supportsSetExpression = true
  stop({ recursive, unpack(frames) })
  render(locals)
  assert(not locals:row(2).changed)
  fake:expect("evaluate", { expression = "pair", frameId = 71, context = "watch" })
  render(watch)
  reply({ result = "Pair", variablesReference = 90, indexedVariables = 3 })
  render(watch)
  expect(90, 0)
  assert(watch:expand(watch:row(2)))
  reply({ variables = { { name = "0", value = "a" }, { name = "1", value = "b" } } })
  render(watch)
  H.eq(13, #fake.log, "second page is lazy")
  expect(90, 2)
  assert(watch:open(watch:row(5)))
  reply({ variables = { { name = "2", value = "c" } } })
  render(watch)
  H.eq("c", watch:row(5).node.value)
  fake:expect("setVariable", { variablesReference = 90, name = "2", value = "d" })
  assert(watch:set(watch:row(5)))
  answer("d")
  reply(nil, { message = "Denied" })
  H.eq(1, writes)
  fake:expect("setExpression", { frameId = 71, expression = "pair", value = "other" })
  assert(watch:set(watch:row(2)))
  answer("other")
  watch:detach()
  reply({ value = "other" })
  H.eq(2, writes, "sent writes still invalidate after detach")
  H.eq(16, #fake.log)
  -- Until the replacement rows have actually rendered, the old references
  -- must stay unusable, even between a variables callback and the redraw.
  dap.capabilities.supportsVariablePaging = nil
  local fallback = { id = 90, name = "new", scopes = { { name = "Local", variablesReference = 121 } } }
  stop({ fallback })
  expect(121)
  render(locals)
  local many = {}
  for i = 1, 25 do
    many[i] = { name = "child" .. i, value = tostring(i) }
  end
  reply({ variables = many })
  assert(not locals:can_set(locals:row(2)))
  render(locals)
  H.eq("child12", locals:row(13).node.name)
  H.eq(nil, locals:row(14), "bounded unpaged fallback")
  assert(locals:set(locals:row(2)))
  locals:detach()
  locals:attach(win)
  render(locals)
  answer("18")
  H.eq(17, #fake.log, "old prompt cannot write after reattachment")
  locals:invalidate()
  expect(121)
  render(locals)
  locals:detach()
  reply({ variables = {} })
  locals:attach(win)
  expect(121)
  render(locals)
  reply(nil, { message = "Busy" })
  render(locals)
  H.eq("Busy", locals:row(2).node.error)
  expect(121)
  assert(locals:open(locals:row(2)))
  reply({ variables = many })
  render(locals)
  H.eq("child1", locals:row(2).node.name)
  H.eq(20, #fake.log)
  assert(refreshes > 0)
  watch:dispose()
  locals:dispose()
  locals:dispose()
  registers:dispose()
  session:dispose()
  vim.ui.input = original_input
end)
