local H = {}
local api = vim.api
local root = assert(vim.uv.fs_realpath("."))
vim.opt.runtimepath:prepend(root)

function H.eq(expected, actual, label)
  if not vim.deep_equal(expected, actual) then
    error(("%s: expected %s, got %s"):format(label or "mismatch", vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

function H.wait(predicate, label, ms)
  assert(vim.wait(ms or 1000, predicate, 5), "timeout: " .. (label or "condition"))
end

function H.load(name)
  local path = "lua/" .. name:gsub("%.", "/")
  local file = api.nvim_get_runtime_file(path .. ".lua", false)[1]
    or api.nvim_get_runtime_file(path .. "/init.lua", false)[1]
  assert(file and vim.startswith(assert(vim.uv.fs_realpath(file)), root .. "/lua/"), "not from checkout: " .. name)
  assert(not package.loaded[name] and not package.preload[name], "load before other imports: " .. name)
  return require(name)
end

local fakes
function H.run(test)
  local origin = api.nvim_get_current_win()
  local existing = {}
  for _, win in ipairs(api.nvim_list_wins()) do
    existing[win] = true
  end
  local old = vim.env.XDG_STATE_HOME
  local tmp = vim.fn.tempname()
  assert(vim.fn.mkdir(tmp, "p", 448) == 1)
  vim.env.XDG_STATE_HOME = tmp
  fakes = {}
  local ok, err = xpcall(function()
    H.state = vim.fn.stdpath("state")
    assert(vim.startswith(H.state, tmp .. "/"), "state not isolated")
    test()
    for _, fake in ipairs(fakes) do
      assert(not fake.failure, fake.failure)
      H.eq({}, fake.expected, "missing requests")
      H.eq({}, fake.queue, "undelivered messages")
    end
  end, debug.traceback)
  for _, win in ipairs(api.nvim_list_wins()) do
    if not existing[win] and api.nvim_win_is_valid(win) then
      pcall(api.nvim_win_close, win, true)
    end
  end
  if api.nvim_win_is_valid(origin) then
    api.nvim_set_current_win(origin)
  end
  vim.env.XDG_STATE_HOME = old
  vim.fn.delete(tmp, "rf")
  if not ok then
    error(err, 0)
  end
end

local function notify(listeners, ...)
  for key, listener in pairs(listeners) do
    if listener(...) then
      listeners[key] = nil
    end
  end
end

function H.fake()
  local fake = { log = {}, queue = {}, expected = {} }
  table.insert(fakes, fake)
  local listeners = { before = vim.defaulttable(), after = vim.defaulttable(), on_session = {} }
  local focused, count = nil, 0
  fake.dap = {
    listeners = listeners,
    defaults = vim.defaulttable(),
    session = function()
      return focused
    end,
    set_session = function(session)
      local old = focused
      focused = session
      if old ~= session then
        for _, fn in pairs(listeners.on_session) do
          fn(old, session)
        end
      end
    end,
  }

  function fake:expect(command, args)
    table.insert(self.expected, { command = command, args = args })
  end

  function fake:session()
    count = count + 1
    local s = {
      id = count,
      seq = 1,
      threads = {},
      capabilities = {},
      on_close = {},
      config = { name = "mix", type = "codelldb", cwd = root },
    }
    function s:request(command, args, cb)
      local expected = table.remove(fake.expected, 1)
      if not expected or expected.command ~= command or (expected.args and not vim.deep_equal(expected.args, args)) then
        fake.failure = "unexpected request: "
          .. command
          .. " "
          .. vim.inspect(args)
          .. "; expected "
          .. vim.inspect(expected)
        error(fake.failure)
      end
      table.insert(fake.log, { session = self, command = command, args = vim.deepcopy(args), seq = self.seq, cb = cb })
      self.seq = self.seq + 1
    end
    function s:close()
      for _, fn in pairs(self.on_close) do
        fn(self)
      end
      self.on_close = {}
    end
    return s
  end

  function fake:reply(index, body, err)
    local req = assert(self.log[index], "unknown request")
    assert(not req.queued, "duplicate reply")
    req.queued = true
    table.insert(self.queue, function()
      notify(listeners.before[req.command], req.session, err, body, req.args, req.seq)
      if req.cb then
        req.cb(err, body, req.seq)
      end
      notify(listeners.after[req.command], req.session, err, body, req.args, req.seq)
    end)
  end

  function fake:event(session, name, body)
    local key = "event_" .. name
    table.insert(self.queue, function()
      notify(listeners.before[key], session, body)
      if session[key] then
        session[key](session, body)
      end
      notify(listeners.after[key], session, body)
    end)
  end

  function fake:deliver(index)
    local fn = assert(table.remove(self.queue, index or 1), "no queued message")
    fn()
  end
  return fake
end

function H.mix()
  local src = { name = "main.rs", path = root .. "/src/main.rs" }
  local pc = "0xffff800000001004"
  return {
    stopped = { threadId = 7, reason = "breakpoint", allThreadsStopped = true },
    stackTrace = {
      stackFrames = {
        { id = 11, name = "mix", source = src, line = 8, column = 3, instructionPointerReference = pc },
        { id = 12, name = "main", source = src, line = 16, column = 1 },
        { id = 13, name = "_start", line = 0, column = 0 },
      },
      totalFrames = 3,
    },
    disassemble = {
      instructions = {
        { address = "0xffff800000001000", instruction = "nop" },
        { address = pc, instruction = "add eax, ecx", location = src, line = 8, symbol = "mix" },
        { address = "0xffff800000001006", instruction = "inc eax" },
        { address = "0xffff800000001008", instruction = "ret", line = 9 },
      },
    },
    scopes = {
      scopes = {
        { name = "Local", presentationHint = "locals", variablesReference = 21, expensive = false },
        { name = "Registers", presentationHint = "registers", variablesReference = 22, expensive = false },
        { name = "Static", variablesReference = 23, expensive = true },
      },
    },
    variables = {
      [21] = {
        variables = {
          { name = "x", type = "i32", value = "42", variablesReference = 0 },
          { name = "pair", type = "Pair", value = "Pair { ... }", variablesReference = 31 },
        },
      },
      [22] = { variables = { { name = "rip", value = pc, variablesReference = 0 } } },
      [31] = { variables = { { name = "left", type = "i32", value = "7", variablesReference = 0 } } },
    },
  }
end

return H
