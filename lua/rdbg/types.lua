-- Shared vocabulary only. Requiring this module must not load dap or install hooks.
---@alias RdbgView 'source'|'assembly'|'locals'|'watch'|'registers'|'memory'|'stack'|'threads'|'breakpoints'|'output'|'repl'
---@alias RdbgPhase 'idle'|'starting'|'running'|'paused'|'exited'|'disconnected'|'error'
---@alias RdbgChange 'session'|'phase'|'stop'|'selection'|'data'

---@class RdbgContext
---@field session? table Focused dap.Session (opaque identity)
---@field session_id? integer
---@field generation integer Request validity epoch
---@field stop_id integer Execution stop, not a render counter
---@field thread_id? integer Selected thread
---@field frame? table Selected DAP StackFrame
---@field stopped_thread_id? integer
---@field stopped_frame? table Executing DAP StackFrame
---@field capabilities table
---@field root? string Canonical project directory
---@field phase RdbgPhase
---@field reason? string
---@field exception? {type?:string, message?:string, details?:string} Exception stop summary
---@field exit_code? integer
---@field terminal_helper? boolean Terminal job is separate from the program

---@class RdbgSession
---@field context fun(self:RdbgSession):RdbgContext
---@field subscribe fun(self:RdbgSession, fn:fun(ctx:RdbgContext, change:RdbgChange)):fun()
---@field request fun(self:RdbgSession, ctx:RdbgContext, command:string, args:table, cb:fun(err:table?, body:table?)):fun()
---@field select_frame fun(self:RdbgSession, thread_id:integer, frame:table)
---@field select_thread fun(self:RdbgSession, thread_id:integer)
---@field return_to_pc fun(self:RdbgSession)
---@field dispose fun(self:RdbgSession)

---@class RdbgLocation
---@field path string Canonical absolute path
---@field line integer One-based
---@field column? integer One-based

---@class RdbgRow
---@field id string Stable logical identity within view
---@field location? RdbgLocation
---@field address? string Exact adapter address, never a Lua number
---@field parent_id? string
---@field expandable? boolean
---@field data? table Provider payload

---@class RdbgPanel
---@field id RdbgView
---@field attach fun(self:RdbgPanel, win:integer)
---@field render fun(self:RdbgPanel, ctx:RdbgContext)
---@field row fun(self:RdbgPanel, line:integer):RdbgRow?
---@field detach fun(self:RdbgPanel)
---@field dispose fun(self:RdbgPanel)

---@class RdbgTarget
---@field view? RdbgView
---@field win? integer
---@field row? RdbgRow
---@field col? integer Zero-based byte column
---@field pane? string Destination for move

---@class RdbgAction
---@field id string
---@field label string
---@field hint? string Short label for footer
---@field keys string[]
---@field enabled fun(ctx:RdbgContext, target:RdbgTarget):boolean, string?
---@field run fun(ctx:RdbgContext, target:RdbgTarget)

return {
  views = { "source", "assembly", "locals", "watch", "registers", "memory", "stack", "threads", "breakpoints", "output", "repl" },
}
