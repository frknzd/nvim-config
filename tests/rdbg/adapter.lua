-- supportsMemoryReferences opt-in: pinned nvim-dap omits it from initialize.
local H = dofile("tests/rdbg/helpers.lua")
H.run(function()
  H.load("rdbg.adapter")
  local Session = H.load("rdbg.session")
  local f = H.fake()
  local sent = {}
  local function original(s, command, args, cb)
    table.insert(sent, { s = s, command = command, args = vim.deepcopy(args), cb = cb })
    return "result"
  end
  local class = { request = original }
  local instance = setmetatable({}, { __index = class })

  -- No class (fake dap is not package.loaded.dap): nothing installed.
  local plain = Session.new({ dap = f.dap })
  plain:dispose()
  H.eq(original, class.request, "untouched without class")

  local bridge = Session.new({ dap = f.dap, session_class = class })
  assert(class.request ~= original, "request hook installed")
  local cb = function() end
  H.eq("result", instance:request("initialize", { clientID = "neovim" }, cb))
  H.eq({ command = "initialize", args = { clientID = "neovim", supportsMemoryReferences = true } }, {
    command = sent[1].command,
    args = sent[1].args,
  })
  assert(sent[1].s == instance and sent[1].cb == cb, "self and callback forwarded")
  -- Explicit client choice wins; other requests are untouched; nil args safe.
  instance:request("initialize", { supportsMemoryReferences = false })
  H.eq({ supportsMemoryReferences = false }, sent[2].args)
  instance:request("variables", { variablesReference = 1 })
  H.eq({ variablesReference = 1 }, sent[3].args)
  instance:request("threads", nil)
  H.eq(nil, sent[4].args)

  bridge:dispose()
  H.eq(original, class.request, "restored on dispose")

  -- Shadowed by a later wrapper: leave it, but stop advertising once disposed.
  bridge = Session.new({ dap = f.dap, session_class = class })
  local ours = class.request
  local other = function(...)
    return ours(...)
  end
  class.request = other
  bridge:dispose()
  H.eq(other, class.request, "foreign wrapper kept")
  instance:request("initialize", {})
  H.eq({}, sent[5].args)
end)
