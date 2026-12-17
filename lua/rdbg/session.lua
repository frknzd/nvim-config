local adapter = require("rdbg.adapter")
local Session = {}
Session.__index = Session
local active = {}

local function id(frame)
  return frame and frame.id
end

-- A caller's identity includes its callers, not the current callee or an
-- adapter-assigned id. Don't guess across unknown frames or partial stacks.
local function caller(frames, selected)
  if not frames then
    return
  end
  local path
  for i, f in ipairs(frames) do
    if i > 1 and f.id == selected then
      path = {}
    end
    if path then
      if not f.name or f.name == "" then
        return
      end
      table.insert(path, { f.name, f.moduleId, f.source and f.source.path })
    end
  end
  return path
end

function Session.new(opts)
  local dap = opts.dap
  if active[dap] then
    active[dap]:dispose()
  end
  local self = setmetatable({
    dap = dap,
    first = 0,
    subscribers = {},
    roots = setmetatable({}, { __mode = "k" }),
    state = { phase = "idle", generation = 0, stop_id = 0, capabilities = {} },
  }, Session)
  self.restore = adapter.new(opts, self)
  active[dap] = self
  return self
end

function Session:context()
  local ctx = {}
  for k, v in pairs(self.state) do
    ctx[k] = k == "session" and v or vim.deepcopy(v)
  end
  return ctx
end

function Session:subscribe(fn)
  local token = {}
  self.subscribers[token] = fn
  return function()
    self.subscribers[token] = nil
  end
end

function Session:publish(change)
  local c = self.state
  if change ~= "data" then
    self.scope_read = nil
    c.generation = c.generation + 1
  end
  if c.session then
    c.capabilities = vim.deepcopy(c.session.capabilities)
  end
  for _, fn in pairs(self.subscribers) do
    fn(self:context(), change)
  end
end

function Session:focus(s, restart, stop)
  self.closing = false
  if not s then
    local c = self.state
    c.session = nil
    if c.phase ~= "exited" and c.phase ~= "error" then
      c.phase = "disconnected"
    end
    self:publish("phase")
    return
  end
  local cwd = (s.config or {}).cwd
  if type(cwd) ~= "string" or cwd == "" then
    cwd = vim.fn.getcwd()
  end
  self.roots[s] = self.roots[s] or vim.uv.fs_realpath(cwd) or vim.fs.abspath(cwd)
  self.state = {
    session = s,
    session_id = s.id,
    root = self.roots[s],
    generation = self.state.generation,
    phase = (restart or s.initialized) and "running" or "starting",
    stop_id = 0,
  }
  self.first, self.path = 0, nil
  self:publish("session")
  if stop then
    self:stop(stop.body, stop.first, stop.previous)
  elseif not restart and s.stopped_thread_id then
    self:stop({ threadId = s.stopped_thread_id }, 0)
  end
end

function Session:initialized()
  if self.state.phase == "starting" then
    self:running()
  elseif self.state.phase ~= "running" then
    self:focus(self.state.session, true)
  end
end

function Session:running()
  local c = self.state
  if c.phase ~= "paused" and c.phase ~= "starting" then
    return
  end
  c.phase, c.reason = "running", nil
  self:publish("phase")
end

function Session:finish(phase, code, reason)
  local c = self.state
  if c.phase == "exited" and c.exit_code ~= nil then
    return
  end
  if phase == "disconnected" and (c.phase == "exited" or c.phase == "error") then
    return
  end
  if c.phase == phase and code == c.exit_code then
    return
  end
  c.phase, c.exit_code, c.reason = phase, code, reason
  self:publish("phase")
end

function Session:stop(body, first, previous)
  local c = self.state
  local s = c.session
  if c.phase == "paused" and s.stopped_thread_id and body.threadId and body.threadId ~= s.stopped_thread_id then
    self:publish("data")
    return
  end
  self.first, self.reads, self.waiters, self.stacks = first, { scopes = {}, variables = {} }, {}, {}
  self.selection, self.partial = nil, false
  c.phase, c.reason, c.stop_id = "paused", body.reason, c.stop_id + 1
  c.stopped_thread_id = body.threadId or s.stopped_thread_id
  c.thread_id, c.frame, c.stopped_frame = c.stopped_thread_id, nil, nil
  local thread = s.threads[c.thread_id]
  if thread and s.current_frame and s.current_frame ~= previous then
    self.stacks[c.thread_id] = thread.frames or { s.current_frame }
    c.stopped_frame = self.stacks[c.thread_id][1]
    c.frame = c.stopped_frame
  end
  self:publish("stop")
end

function Session:frames(thread, body, err, pending)
  local c = self.state
  local frames = body and body.stackFrames
  if thread ~= c.stopped_thread_id or c.stopped_frame then
    return
  end
  if err or not frames or not frames[1] then
    c.reason = (err and err.message) or "Stack unavailable"
    self:publish("data")
    return
  end
  self:pending("scopes", pending)
  self.stacks[thread] = frames
  c.stopped_frame = frames[1]
  if c.frame then
    self:publish("data")
    return
  end
  local frame = frames[1]
  self.partial = body.totalFrames and body.totalFrames > #frames
  if not self.partial and self.path and self.path.thread == thread then
    local candidate = frames[#frames - #self.path.calls + 1]
    if candidate and vim.deep_equal(self.path.calls, caller(frames, candidate.id)) then
      frame = candidate
    end
  end
  self.path = nil
  self:select_frame(thread, frame)
end

function Session:current(ctx)
  local c = self.state
  local thread = c.session and c.session.threads[c.stopped_thread_id]
  -- _step clears the stopped flag before sending its request. Reject even
  -- replies scheduled before the step response or continued event arrives.
  return not self.disposed
    and not self.closing
    and not (thread and thread.stopped == false)
    and c.phase == "paused"
    and ctx.phase == c.phase
    and ctx.session == c.session
    and c.session == self.dap.session()
    and not c.session.closed
    and ctx.generation == c.generation
    and ctx.stop_id == c.stop_id
    and ctx.thread_id == c.thread_id
    and id(ctx.frame) == id(c.frame)
end

function Session:pending(command, requests)
  for ref, seq in pairs(requests) do
    self.reads[command][ref] = seq
    self.waiters[seq] = {}
  end
end

function Session:complete(seq, err, body)
  local callbacks = self.waiters and self.waiters[seq]
  if not callbacks or not self:current(self.state) then
    return
  end
  self.waiters[seq] = nil
  for _, cb in ipairs(callbacks) do
    cb(err, body)
  end
  self:publish("data")
end

function Session:request(ctx, command, args, cb)
  if not self:current(ctx) then
    return function() end
  end
  local cancelled, sent
  local function done(err, body)
    if sent then
      return
    end
    sent = true
    vim.schedule(function()
      if not cancelled and self:current(ctx) then
        cb(err, body)
      end
    end)
  end
  local refs = self.reads[command]
  local waiting = refs and self.waiters[refs[args.frameId or args.variablesReference]]
  if command == "scopes" and self.state.frame and args.frameId == self.state.frame.id and self.state.frame.scopes then
    done(nil, { scopes = vim.deepcopy(self.state.frame.scopes) })
  elseif waiting and vim.tbl_count(args) == 1 and ctx.thread_id == ctx.stopped_thread_id then
    table.insert(waiting, done)
  else
    local deliver = done
    -- Multiple inspectors may need scopes for the same non-native frame.
    -- Share that read within one generation, never across a reselection.
    if command == "scopes" and args.frameId == id(ctx.frame) then
      if self.scope_read then
        table.insert(self.scope_read, done)
        return function()
          cancelled = true
        end
      end
      local callbacks = { done }
      self.scope_read = callbacks
      deliver = function(err, body)
        if self.scope_read == callbacks then
          self.scope_read = nil
        end
        for _, listener in ipairs(callbacks) do
          listener(err, body)
        end
      end
    end
    local ok, err = pcall(ctx.session.request, ctx.session, command, args, deliver)
    if not ok then
      deliver({ message = tostring(err) })
    end
  end
  return function()
    cancelled = true
  end
end

function Session:select_frame(thread, frame)
  local c = self.state
  local t = c.session and c.session.threads[thread]
  if not self:current(c) or not t or not t.stopped or not id(frame) then
    return false
  end
  self.selection = nil
  if c.thread_id == thread and id(c.frame) == frame.id then
    return true
  end
  -- Retain the native object for its late scopes; don't retain mutable
  -- snapshots supplied by a panel for a manually chosen frame.
  c.thread_id, c.frame = thread, frame == c.stopped_frame and frame or vim.deepcopy(frame)
  local calls = not self.partial and caller(self.stacks[thread], frame.id)
  self.path = calls and { thread = thread, calls = calls }
  self:publish("selection")
  return true
end

function Session:select_thread(thread)
  local c = self.state
  local t = c.session and c.session.threads[thread]
  if not self:current(c) or not t or not t.stopped then
    return false
  end
  local frames = self.stacks[thread] or (c.stop_id == 1 and t.frames)
  if frames and frames[1] then
    self.stacks[thread] = frames
    return self:select_frame(thread, frames[1])
  end
  if self.selection and self.selection.thread == thread then
    return true
  end
  local selection = { thread = thread }
  self.selection = selection
  self:request(self:context(), "stackTrace", { threadId = thread, startFrame = 0 }, function(err, body)
    if self.selection ~= selection then
      return
    end
    self.selection = nil
    local stack = body and body.stackFrames
    if not err and stack and stack[1] then
      self.stacks[thread] = stack
      self:select_frame(thread, stack[1])
    else
      c.reason = (err and err.message) or "Stack unavailable"
      self:publish("data")
    end
  end)
  return true
end

function Session:return_to_pc()
  local c = self.state
  return self:select_frame(c.stopped_thread_id, c.stopped_frame)
end

function Session:dispose()
  if self.disposed then
    return
  end
  self.disposed = true
  self.state.generation = self.state.generation + 1
  self.subscribers = {}
  self.restore()
  active[self.dap] = nil
end

return Session
