local Variables = require("rdbg.variables")
local Store = require("rdbg.watch_store")
local api = vim.api
local M = {}

local function rows(project, loading)
  local nodes = {}
  for i, item in ipairs(project.items) do
    nodes[i] = {
      name = item.expression,
      key = item.key,
      loading = loading,
      error = not loading and "Frame unavailable" or nil,
    }
  end
  if project.store.error then
    table.insert(nodes, 1, { name = "Memory only", error = project.store.error })
  end
  return nodes
end

local function evaluate(expression, indices, nodes, ctx, request, publish)
  local function retry()
    -- A watch can have side effects. Only retry this expression on Enter,
    -- and disable retry on all duplicates before the next render.
    for _, index in ipairs(indices) do
      local node = nodes[index]
      node.error, node.retry, node.loading = nil, nil, true
    end
    publish(nodes)
    evaluate(expression, indices, nodes, ctx, request, publish)
  end
  request("evaluate", { expression = expression, context = "watch", frameId = ctx.frame.id }, function(err, body)
    for _, index in ipairs(indices) do
      local result
      if err or not body or type(body.result) ~= "string" then
        local message = type(err) == "table" and err.message or type(err) == "string" and err
        result = { name = expression, error = "Enter to retry: " .. (message or "Evaluation failed"), retry = retry }
      else
        result = Variables.node(expression, body)
      end
      result.key = nodes[index].key
      nodes[index] = result
    end
    publish(nodes)
  end)
end

local function load(project, ctx, request, publish)
  local nodes = rows(project, true)
  publish(nodes)
  -- Duplicate entries share one evaluation, but have independent subtrees.
  local slots = {}
  for i, node in ipairs(nodes) do
    if node.loading then
      local expression = node.name
      if slots[expression] then
        table.insert(slots[expression], i)
      else
        slots[expression] = { i }
        evaluate(expression, slots[expression], nodes, ctx, request, publish)
      end
    end
  end
end

-- i/e/d are dispatched by the shared action registry, not panel-local maps.
function M.new(opts)
  local project, session, root
  local projects, serial = setmetatable({}, { __mode = "k" }), 0
  local function entry(expression)
    serial = serial + 1
    return { key = tostring(serial), expression = expression }
  end
  local panel = Variables.new(vim.tbl_extend("force", opts, {
    id = "watch",
    empty = "No watches · i to add",
    load = function(ctx, request, publish)
      load(project, ctx, request, publish)
    end,
  }))

  function panel:render(ctx)
    if ctx.session and (session ~= ctx.session or root ~= ctx.root) then
      session, root = ctx.session, ctx.root
      local canonical = Store.root(root)
      local key = canonical or session
      if not projects[key] then
        local store, list = Store.new(canonical)
        projects[key] = { store = store, items = vim.tbl_map(entry, list) }
      end
      project = projects[key]
      self.nodes = rows(project, false)
      self.prompt = nil
    elseif project and ctx.phase == "paused" and not ctx.frame then
      self.nodes = rows(project, false)
    end
    Variables.render(self, ctx)
  end

  local function editable()
    local ctx = panel.session:context()
    local win = panel.win
    if
      project
      and ctx.session == session
      and ctx.root == root
      and ctx.phase == "paused"
      and win
      and api.nvim_win_is_valid(win)
      and api.nvim_win_get_buf(win) == panel.tree.buf
      and api.nvim_win_get_tabpage(win) == api.nvim_get_current_tabpage()
      and (not opts.layout or opts.layout:win(panel.id) == win)
    then
      return ctx.generation
    end
  end

  local function owner(row)
    if not row or panel:row(row.line) ~= row then
      return
    end
    while row.parent_id do
      row = panel.tree.index[row.parent_id]
    end
    for i, item in ipairs(project.items) do
      if item.key == row.node.key then
        return i
      end
    end
  end

  local function changed()
    project.store:save(vim.tbl_map(function(item)
      return item.expression
    end, project.items))
    panel.nodes = rows(project, false)
    panel:invalidate()
  end

  local function input(index)
    local generation = editable()
    if not generation then
      return false, "Pause to edit watches"
    end
    local token = {}
    panel.prompt = token
    local default = index and project.items[index].expression or ""
    vim.ui.input({ prompt = index and "Edit watch: " or "Add watch: ", default = default }, function(text)
      if panel.prompt ~= token or editable() ~= generation then
        return
      end
      panel.prompt = nil
      local expression = vim.trim(text or "")
      if expression == "" or expression == default then
        return
      end
      if index then
        project.items[index].expression = expression
      else
        table.insert(project.items, entry(expression))
      end
      changed()
    end)
    return true
  end

  function panel:add()
    return input()
  end

  function panel:edit(row)
    local index = editable() and owner(row)
    if not index then
      return false, "Select a watch while paused"
    end
    return input(index)
  end

  function panel:delete(row)
    local index = editable() and owner(row)
    if not index or row.parent_id then
      return false, "Select a watch root while paused to delete it"
    end
    table.remove(project.items, index)
    changed()
    return true
  end

  return panel
end

return M
