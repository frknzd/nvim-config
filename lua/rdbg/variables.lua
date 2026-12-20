-- Share opts.provider = {} across inspectors. Watch supplies load(ctx, request,
-- publish): request(command, args, cb) is selection/attachment guarded; publish
-- an ordered node array after each evaluation. Call :invalidate() on list edits.
local Tree = require("rdbg.table")
local api = vim.api
local Panel = {}
Panel.__index = Panel

-- Include the selected activation and all its callers. In particular, two
-- recursive calls with identical names and locations are not the same frame.
local function frame_key(session, ctx)
  local frames = session.stacks and session.stacks[ctx.thread_id]
  if not frames or session.partial then
    return
  end
  local path
  for _, frame in ipairs(frames) do
    if frame.id == ctx.frame.id then
      if path then
        return
      end
      path = {}
    end
    if path then
      if not frame.name or frame.name == "" then
        return
      end
      table.insert(path, { frame.name, frame.moduleId, frame.source and frame.source.path })
    end
  end
  return path
end

-- Public constructor for Watch evaluation results. Never retain a native
-- variable's parent pointer (nvim-dap adds cycles to populated scopes).
function Panel.node(name, value, parent)
  local hint = value.presentationHint or {}
  return {
    name = name,
    value = value.result or value.value,
    type = value.type,
    expandable = (value.variablesReference or 0) > 0,
    data = {
      ref = value.variablesReference,
      memoryReference = value.memoryReference,
      parent = parent,
      expression = not parent and name or value.evaluateName,
      readonly = vim.tbl_contains(hint.attributes or {}, "readOnly"),
      named = value.namedVariables,
      indexed = value.indexedVariables,
    },
  }
end

function Panel.new(opts)
  local self = setmetatable({
    id = opts.id,
    opts = opts,
    session = opts.session,
    provider = opts.provider or {},
    refresh = opts.refresh,
    nodes = {},
    pending = {},
  }, Panel)
  self.tree = Tree.new({
    id = self.id,
    empty = opts.empty or (opts.id == "registers" and "Registers unavailable" or "No locals"),
    grid = opts.id == "registers",
    limit = opts.limit,
    frame_key = opts.frame_key or function(ctx)
      return frame_key(self.session, ctx)
    end,
  })
  return self
end

local function attached(self)
  return self.win
    and api.nvim_win_is_valid(self.win)
    and api.nvim_win_get_tabpage(self.win) == api.nvim_get_current_tabpage()
    and (not self.opts.layout or self.opts.layout:win(self.id) == self.win)
    and api.nvim_win_get_buf(self.win) == self.tree.buf
end

local function current(self)
  local ctx = self.session:context()
  return self.ready
    and attached(self)
    and ctx.phase == "paused"
    and ctx.frame
    and ctx.generation == self.generation
    and self.revision == self.provider.revision
    and self.tree.ctx.generation == ctx.generation
    and self.tree.nodes == self.nodes
end

local function reset(self)
  for _, cancel in pairs(self.pending) do
    cancel()
  end
  self.pending, self.generation, self.ready, self.prompt = {}, nil, false, nil
end

function Panel:invalidate()
  reset(self)
  self.refresh()
end

local function request(self, ctx, command, args, cb)
  local pending, token = self.pending, {}
  pending[token] = self.session:request(ctx, command, args, function(err, body)
    pending[token] = nil
    if pending ~= self.pending or self.revision ~= self.provider.revision then
      return
    end
    if not attached(self) then
      reset(self)
      return
    end
    cb(err, body)
  end)
end

local function scope_for(id, scopes)
  local fallback
  for _, scope in ipairs(scopes or {}) do
    if scope.presentationHint == id then
      return scope
    end
    local name = (scope.name or ""):lower()
    if not scope.presentationHint and (name == id or (id == "locals" and name == "local")) then
      fallback = scope
    end
  end
  return fallback
end

local function failure(err, retry)
  return { name = "Retry (Enter)", error = err and err.message or "Values unavailable", retry = retry }
end

-- Only fetch the next page on explicit activation. Adapters without paging
-- can return arbitrarily many values; bound both conversion and rendering.
local function children(self, ctx, data, nodes, publish, cached)
  local args = { variablesReference = data.ref }
  local start = #nodes
  local paging = not cached and ctx.capabilities.supportsVariablePaging
  local count = paging and (self.opts.page_size or 100) or (self.opts.limit or 1000)
  if paging then
    args.start, args.count = start, count
  end
  local function more()
    nodes[#nodes] = { name = "Loading…", loading = true }
    publish(nodes)
    local page = vim.list_slice(nodes, 1, #nodes - 1)
    children(self, ctx, data, page, publish)
  end
  local function received(err, body)
    local list = body and body.variables
    if err or not list then
      nodes[start + 1] = failure(err, more)
    else
      for i = 1, math.min(#list, count) do
        local value = list[i]
        nodes[start + i] = Panel.node(value.name, value, data.ref)
      end
      local total = (data.named or 0) + (data.indexed or 0)
      if paging and #list == count and (total == 0 or #nodes < total) then
        table.insert(nodes, { name = "More… (Enter)", retry = more })
      elseif #list > count then
        table.insert(nodes, { name = "… more rows omitted" })
      end
    end
    publish(nodes)
  end
  if cached then
    received(nil, { variables = cached })
  else
    request(self, ctx, "variables", args, received)
  end
end

local function load(self, ctx)
  reset(self)
  local shared = self.provider
  self.generation, self.revision = ctx.generation, shared.revision
  local pending = self.pending
  local function publish(nodes)
    if self.pending == pending then
      self.nodes, self.ready = nodes, true
      self.refresh()
    end
  end
  if self.opts.load then
    self.opts.load(ctx, function(command, args, cb)
      request(self, ctx, command, args, cb)
    end, publish)
    return
  end
  local function scopes(err, body)
    if err or not (body and body.scopes) then
      publish({ failure(err, function()
        self:invalidate()
      end) })
      return
    end
    shared.generation, shared.scopes = ctx.generation, body.scopes
    local scope = scope_for(self.id, body.scopes)
    if not scope or (scope.variablesReference or 0) <= 0 then
      publish({})
      return
    end
    -- Native scope.variables is a stop-time snapshot, even after a write
    -- and a round trip through another selected frame in this stop.
    local written = shared.written == ctx.stop_id and shared.session == ctx.session
    local cached = not written and scope.variables
    local sink = publish
    if self.id == "registers" then
      -- CodeLLDB nests register sets; other adapters get one "Registers" group.
      sink = function(nodes)
        for _, node in ipairs(nodes) do
          if not node.expandable then
            nodes = { { name = scope.name or "Registers", expandable = true, children = nodes } }
            break
          end
        end
        publish(nodes)
      end
    end
    children(self, ctx, Panel.node(scope.name, scope).data, {}, sink, cached)
  end
  if ctx.frame.scopes then
    scopes(nil, ctx.frame)
  elseif shared.generation == ctx.generation then
    scopes(nil, shared)
  else
    request(self, ctx, "scopes", { frameId = ctx.frame.id }, scopes)
  end
end

function Panel:attach(win)
  win = win == 0 and api.nvim_get_current_win() or win
  if self.win and self.win ~= win then
    self:detach()
  end
  self.win = win
  self.tree:render(win, self.nodes, { phase = "running" })
end

function Panel:render(ctx)
  if not attached(self) then
    return
  end
  if ctx.phase ~= "paused" or not ctx.frame then
    reset(self)
  elseif ctx.generation ~= self.generation or self.revision ~= self.provider.revision then
    load(self, ctx)
  end
  -- Keep the previous snapshot while waiting, without advancing its diff baseline.
  local visible = self.nodes
  if self.filter and self.filter ~= "" then
    local needle = self.filter:lower()
    visible = {}
    for _, node in ipairs(self.nodes) do
      local name = (node.name or ""):lower()
      local value = (tostring(node.value or "")):lower()
      if name:find(needle, 1, true) or value:find(needle, 1, true) then
        visible[#visible + 1] = node
      end
    end
  end
  local rows = self.tree:render(self.win, visible, self.ready and ctx or { phase = "running" })
  if self.ready then
    for _, row in ipairs(rows) do
      local node = row.node
      if row.expanded and not node.children and not node.fetching and node.data then
        node.fetching = true
        children(self, ctx, node.data, {}, function(list)
          node.children, node.fetching = list, nil
          self.refresh()
        end)
      end
    end
  end
end

function Panel:row(line)
  return self.tree:row(line)
end

-- Column-aware: the Registers grid has several rows (cells) per line.
function Panel:row_at(line, col)
  return self.tree:row_at(line, col)
end

function Panel:set_filter(query)
  self.filter = query and query ~= "" and query or nil
  self.refresh()
  return true
end

function Panel:yank(row)
  if row and self.tree.index[row.id] ~= row then
    return false, "Selection changed"
  end
  if not self.tree:yank(row) then
    return false, "Select a value"
  end
  return true
end

function Panel:open(row)
  if row and row.node.retry then
    if not current(self) or self.tree.index[row.id] ~= row then
      return false, "Selection changed"
    end
    local retry = row.node.retry
    row.node.retry = nil
    retry()
    return true
  end
  return self.tree:open(row)
end

function Panel:expand(row)
  if not current(self) then
    return false, "Pause and select a frame first"
  end
  if self.tree:expand(row) then
    self:render(self.session:context())
    return true
  end
  return false
end

function Panel:collapse(row)
  return self.tree:collapse(row)
end

local function write_target(self, row)
  if not current(self) then
    return nil, "Pause and select a frame first"
  end
  if not row or self.tree.index[row.id] ~= row or not row.data or row.node.value == nil or row.node.loading then
    return nil, "Select a current value"
  end
  local data = row.data
  if data.readonly then
    return nil, "Value is read-only"
  end
  local ctx = self.session:context()
  if data.parent and ctx.capabilities.supportsSetVariable then
    return "setVariable", { variablesReference = data.parent, name = row.node.name }
  end
  if data.expression and ctx.capabilities.supportsSetExpression then
    return "setExpression", { expression = data.expression, frameId = ctx.frame.id }
  end
  return nil, data.parent and "Adapter cannot edit this value" or "Editing a watch root requires setExpression support"
end

function Panel:can_inspect_memory(row)
  if not current(self) or not row or self.tree.index[row.id] ~= row then
    return false, "Select a current value"
  end
  local ref = row.data and row.data.memoryReference
  if type(ref) ~= "string" or not ref:find("%S") then
    return false, "Value has no memory reference"
  end
  return true
end

function Panel:can_set(row)
  local command, reason = write_target(self, row)
  if not command then
    return false, reason
  end
  return true
end

function Panel:set(row)
  local command, args = write_target(self, row)
  if not command then
    return false, args
  end
  local ctx, token = self.session:context(), {}
  self.prompt = token
  vim.ui.input({ prompt = "Set " .. row.node.name .. ": ", default = row.node.value }, function(value)
    if self.prompt ~= token then
      return
    end
    self.prompt = nil
    if not value or not value:find("%S") then
      return
    end
    local live = self.tree.index[row.id]
    if not live or live.node ~= row.node or write_target(self, live) ~= command then
      return
    end
    args.value = value
    -- A sent write may succeed even if the user switches panes. Invalidate
    -- all consumers, but only surface failures in the original attachment.
    local pending = self.pending
    self.session:request(ctx, command, args, function(err)
      if self.disposed then
        return
      end
      if err then
        if pending == self.pending and current(self) then
          row.node.error = err.message or "Write failed; retry with s"
          self.refresh()
        end
        return
      end
      local shared = self.provider
      shared.revision = (shared.revision or 0) + 1
      shared.written, shared.session = ctx.stop_id, ctx.session
      if self.opts.on_write then
        self.opts.on_write(ctx)
      end
      self.refresh()
    end)
  end)
  return true
end

-- Data breakpoints (watchpoints). dataBreakpointInfo needs the current stop's
-- variablesReference, so only current value rows qualify; the adapter decides
-- (dataId = null + description). Only its reported accessTypes are offered.
local function data_target(self, row)
  if not current(self) then
    return nil, "Pause and select a frame first"
  end
  if not row or self.tree.index[row.id] ~= row or not row.data or row.node.value == nil or row.node.loading then
    return nil, "Select a current value"
  end
  local ctx = self.session:context()
  if not ctx.capabilities.supportsDataBreakpoints then
    return nil, "Adapter does not support data breakpoints"
  end
  if row.data.parent then
    return { variablesReference = row.data.parent, name = row.node.name }
  end
  if row.data.expression then
    return { name = row.data.expression, frameId = ctx.frame.id }
  end
  return nil, "Value has no data breakpoint target"
end

function Panel:can_watch(row)
  local args, reason = data_target(self, row)
  if not args then
    return false, reason
  end
  return true
end

-- add({ session, dataId, description, name, accessType?, canPersist? }) -> ok, reason?
-- registers the breakpoint; rejections are reported inline on the row.
function Panel:watchpoint(row, add)
  local args, reason = data_target(self, row)
  if not args then
    return false, reason
  end
  local ctx, node, token = self.session:context(), row.node, {}
  self.prompt = token
  local function fail(message)
    node.error = message
    self.refresh()
  end
  request(self, ctx, "dataBreakpointInfo", args, function(err, body)
    if self.prompt ~= token then
      return
    end
    if err then
      self.prompt = nil
      return fail(err.message or "Data breakpoint unavailable")
    end
    if not body or type(body.dataId) ~= "string" then
      self.prompt = nil
      return fail(body and body.description or "Data breakpoint unavailable")
    end
    local access = type(body.accessTypes) == "table" and body.accessTypes or {}
    local function choose(choice)
      if self.prompt ~= token then
        return
      end
      self.prompt = nil
      if #access > 0 and not vim.tbl_contains(access, choice) then
        return -- cancelled
      end
      local ok, why = add({
        session = ctx.session,
        dataId = body.dataId,
        description = body.description or args.name,
        name = node.name,
        accessType = choice,
        canPersist = body.canPersist,
      })
      if not ok then
        fail(why or "Data breakpoint rejected")
      end
    end
    if #access > 1 then
      vim.ui.select(access, { prompt = "Break on " .. node.name .. ": " }, choose)
    else
      choose(access[1])
    end
  end)
  return true
end

function Panel:detach()
  if next(self.pending) then
    reset(self)
  end
  self.prompt, self.win = nil, nil
  self.tree:detach()
end

function Panel:dispose()
  if not self.disposed then
    self:detach()
    reset(self)
    self.tree:dispose()
    self.disposed = true
  end
end

return Panel
