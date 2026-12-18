-- nvim-dap cfa2d58f integration. Do not call _frame_set: it jumps, fetches
-- scopes and changes the frame used by dap's execution commands.
local M = {}
local key = "rdbg.session"

-- Native event_stopped -> stackTrace -> scopes -> variables each start the
-- next request inside the response callback, before the after-listeners run.
-- Join only requests issued during that callback, not arbitrary frame reads.
local function pending(s, first, field)
  local result = {}
  for seq = first, s.seq - 1 do
    local args = (s.message_requests or {})[seq]
    if args and args[field] and vim.tbl_count(args) == 1 then
      result[args[field]] = seq
    end
  end
  return result
end

function M.new(opts, bridge)
  local dap = opts.dap
  local undo = {}
  local function install(tbl, name, fn)
    local old = rawget(tbl, name)
    tbl[name] = fn
    table.insert(undo, function()
      if tbl[name] == fn then
        tbl[name] = old
      end
    end)
  end
  local function listen(when, name, fn)
    install(dap.listeners[when][name], key, function(s, ...)
      if s == dap.session() and s == bridge.state.session then
        fn(s, ...)
      end
    end)
  end

  local close, disposed
  -- Pinned initialize params omit supportsMemoryReferences, and CodeLLDB
  -- then drops Variable.memoryReference despite supportsReadMemoryRequest.
  -- rdbg consumes references, so opt sessions initialized while this bridge
  -- is active in. Keep an explicit client value; never infer addresses.
  local class = opts.session_class
  if class == nil and dap == package.loaded.dap then
    local ok, mod = pcall(require, "dap.session")
    class = ok and type(mod) == "table" and mod or nil
  end
  local request = class and rawget(class, "request")
  if type(request) == "function" then
    install(class, "request", function(s, command, args, ...)
      if
        not disposed
        and command == "initialize"
        and type(args) == "table"
        and args.supportsMemoryReferences == nil
      then
        args.supportsMemoryReferences = true
      end
      return request(s, command, args, ...)
    end)
  end
  local stops = setmetatable({}, { __mode = "k" })
  local function focus(s)
    if disposed or dap.session() ~= s or s == bridge.state.session then
      return
    end
    if close then
      close()
      close = nil
    end
    if s then
      local old = s.on_close[key]
      local function on_close()
        local run = bridge.state
        if run.session == s then
          bridge.closing = true
        end
        vim.schedule(function()
          if not disposed and run == bridge.state and s == run.session then
            bridge:finish("disconnected")
          end
        end)
      end
      s.on_close[key] = on_close
      close = function()
        if s.on_close[key] == on_close then
          s.on_close[key] = old
        end
      end
    end
    local stop = s and stops[s]
    bridge:focus(s, false, stop)
    if s then
      stops[s] = nil
    end
  end
  install(dap.listeners.on_session, key, function(_, s)
    if vim.in_fast_event() then
      vim.schedule(function()
        focus(s)
      end)
    else
      focus(s)
    end
  end)

  -- dap.sessions may focus this session in either order relative to our
  -- after-listener. Consume the stop exactly once in either case.
  install(dap.listeners.before.event_stopped, key, function(s, body)
    local stop = { body = body, first = s.seq, previous = s.current_frame }
    stops[s] = stop
    if s ~= dap.session() then
      vim.schedule(function()
        if stops[s] == stop then
          stops[s] = nil
        end
      end)
    end
  end)
  listen("after", "event_stopped", function(s)
    local stop = stops[s]
    stops[s] = nil
    if stop then
      bridge:stop(stop.body, stop.first, stop.previous)
    end
  end)
  listen("after", "event_initialized", function()
    bridge:initialized()
  end)
  listen("after", "event_continued", function(_, body)
    if body.allThreadsContinued ~= false or body.threadId == bridge.state.stopped_thread_id then
      bridge:running()
    elseif body.threadId == bridge.state.thread_id then
      bridge:return_to_pc()
    end
  end)
  listen("after", "event_thread", function(_, body)
    local c = bridge.state
    if c.phase == "paused" and body.reason == "exited" and body.threadId == c.thread_id then
      if c.thread_id == c.stopped_thread_id then
        bridge:running()
      else
        bridge:return_to_pc()
      end
    else
      bridge:publish("data")
    end
  end)
  listen("before", "event_exited", function(_, body)
    bridge:finish("exited", body and body.exitCode)
  end)
  for _, name in ipairs({ "event_terminated", "disconnect" }) do
    listen("before", name, function()
      bridge:finish("disconnected")
    end)
  end
  for _, name in ipairs({ "initialize", "launch", "attach", "restart" }) do
    listen("before", name, function(s, err)
      if err then
        bridge:finish("error", nil, err.message)
      elseif name == "restart" then
        bridge:focus(s, true)
      end
    end)
  end
  for _, name in ipairs({
    "continue",
    "next",
    "stepIn",
    "stepOut",
    "stepBack",
    "reverseContinue",
    "goto",
    "restartFrame",
  }) do
    listen("after", name, function(_, err, _, args, seq)
      if
        not err
        and seq >= bridge.first
        and (not args or not args.threadId or args.threadId == bridge.state.stopped_thread_id)
      then
        bridge:running()
      end
    end)
  end

  local first, blocked
  for _, cmd in ipairs({ "stackTrace", "source", "scopes" }) do
    install(dap.listeners.before[cmd], key, function(s, _, _, _, seq)
      first = s.seq
      blocked = s ~= dap.session() or s ~= bridge.state.session or seq < bridge.first
    end)
    install(dap.listeners.after[cmd], key, function(s, err, body, args, seq)
      blocked = false
      if s ~= dap.session() or s ~= bridge.state.session or seq < bridge.first or bridge.state.phase ~= "paused" then
        return
      end
      if cmd == "stackTrace" then
        if not args.startFrame or args.startFrame == 0 then
          bridge:frames(args.threadId, body, err, pending(s, first, "frameId"))
        end
      elseif cmd == "source" then
        bridge:pending("scopes", pending(s, first, "frameId"))
      else
        bridge:pending("variables", pending(s, first, "variablesReference"))
        bridge:complete(seq, err, body)
      end
    end)
  end
  listen("after", "variables", function(_, err, body, _, seq)
    bridge:complete(seq, err, body)
  end)
  if opts.switchbuf then
    install(dap.defaults.fallback, "switchbuf", function(...)
      if not blocked and bridge:current(bridge.state) then
        opts.switchbuf(...)
      end
    end)
  end
  if opts.terminal_win_cmd then
    install(dap.defaults.fallback, "terminal_win_cmd", function(config)
      local s = dap.session()
      if s and s == bridge.state.session and config == s.config then
        return opts.terminal_win_cmd(config)
      end
      -- runInTerminal must return a buffer even for a background session.
      -- Leave it in dap's terminal pool without disturbing the focused view.
      return vim.api.nvim_create_buf(false, true)
    end)
  end
  focus(dap.session())
  return function()
    disposed = true
    if close then
      close()
    end
    for _, restore in ipairs(undo) do
      restore()
    end
  end
end

return M
