# rdbg v1 module boundary

This is a specification, not startup code. `types.lua` defines the shared shapes. Coordinate changes by bead note before editing shared contracts. All module names below are under `rdbg`. Constructors are `module.new(opts)`; instance methods use `:`. No self-registration, plugin edits or side effects on require.

## Composition (.14)

`init.setup(opts)` (idempotent), `toggle()`, `hide()`, `dispatch(id, target?)`, `teardown()` are the public entry points. Only cutover (.16) calls setup in production. Inject `opts.dap` (default `require('dap')` at setup), options and dependencies; no module requires the live controller. Construct session, layout, panels, actions, controls and keys in init. `controller` owns `panels[view] = panel`, validates unique IDs, subscribes once and reconciles on session/layout changes. Pass a `refresh()` callback to coalesce invalidations on the main loop; render from **current** state, not the scheduling snapshot. Dispose subscriptions, bindings, controls, panels, layout and session on teardown, including partial setup. All disposal is idempotent.

## Session (.2)

`session.new({dap=dap, switchbuf=route, terminal_win_cmd=terminal})` returns `RdbgSession`. Optional callbacks are injected via closures: Source owns `:switchbuf(buf,line,column)` and Output owns `:terminal_win_cmd(config)` → `buf, win?` (buffer first). Only adapter installs and restores dap defaults. Terminal reuse can bypass this hook. `:context()` is a read-only snapshot (copy mutable DAP data, retain opaque session identity). `:subscribe(fn)` returns unsubscribe; read initial state explicitly. Publish `(ctx, change)` after updating state:

- `session`: focused session replaced or restarted; never follow background events. Reset stop counter and per-run caches. `root` is fixed at launch, not derived from the browsed buffer.
- `phase`: starting, running, paused, exited, disconnected or error; idle before launch. Retain exit code (including zero) through termination. Running/final views show stale snapshots, never live edits.
- `stop`: increment `stop_id` once per new execution stop. `reason` and stopped thread may arrive before frames. `data` means additional data for this stop, not another step.
- Exception stops: `ctx.exception` = `{type?, message?, details?}` (single-line text, nil when nothing is known; display then degrades to `reason`). Seed from stopped `text`/`description`; send `exceptionInfo {threadId}` once per stop only if `supportsExceptionInfoRequest` and the thread is still stopped. Apply the reply (publish `data`) only for the same run, stop and paused phase, rechecked after scheduling; selection changes keep it, resume/new stop/restart discard it.
- `selection`: `:select_thread(id)`, `:select_frame(thread_id, frame)` or `:return_to_pc()` changes inspection, not execution. Resolve stopped threads only. Keep executing and inspected markers distinct. Match an older frame across stops only by unambiguous thread + call context, never recycled frame ID.

`generation` increases monotonically on focus/run changes, resume, stop, selection (including async frame replacement), shutdown and disposal. `:request(ctx, command, args, cb)` is for paused reads/edits; returns a local cancel function, not a protocol sequence number. Reject stale/nonpaused contexts without sending. Deliver `(err, body)` once on main loop only if still current (same session, generation, stop, thread, frame and phase) and not cancelled/disposed. Recheck **after** scheduling. Surface current adapter errors inline. Execution commands use dap actions separately. Panels also cancel superseded requests within an epoch and check attachment before touching windows.

Pinned nvim-dap `cfa2d58f`: `dap.session()`; `dap.listeners.on_session[key](old,new)`; `listeners.before/after.event_stopped[key](session, body)` etc. Truthy event/response listener return removes it. `session:request(command,args,callback)` calls `callback(err,body,seq)` between command listeners `(session,err,body,args,seq)`. `session.on_close[key](session)` may run in a fast event. `event_stopped` does **not** guarantee `current_frame` or scopes. Isolate pinned internals in `adapter.lua`; remove only owned hooks. Pinned `initialize` omits `supportsMemoryReferences` and CodeLLDB then omits `Variable.memoryReference`; while active, adapter wraps `require("dap.session").request` (or `opts.session_class` in tests) to add it to `initialize` args unless the caller set it.

## Placement and rendering

`layout.new({options=options})` (.3) owns windows, winbars, focus, placement and geometry. `:subscribe(fn)` returns unsubscribe (notify after visibility, placement or focus changes). `:show()`, `:hide()`, `:visible()` (boolean), `:dispose()`. `:win(view)` returns a valid visible window or nil, `:view(win)` its current view or nil, `:active()` the focused view or nil outside debug windows. `:panes()` returns visible destination pane IDs in spatial order. `:show_view(view)` activates and focuses it; `:cycle(delta)` cycles local views; `:move(view,pane)`, `:zoom()` (toggle), `:reset()` affect layout only. No focus changes on background refresh. Respect active prompts.

Default pane IDs: `code` (source), `asm` (assembly), `inspector` (locals/watch/registers/memory), `navigation` (stack/threads/breakpoints), `console` (output/repl). Standard merges asm into code; compact uses code + `tools`; very short uses one pane. Temporary folds never overwrite custom placement. Preserve native resizes and view state across zoom, hide and threshold changes.

```lua
layout:move('watch', 'navigation') -- wide: focus existing Watch, not a copy; collapse empty origins
assert(layout:active() == 'watch')
layout:zoom(); layout:zoom() -- restore previous sizes
layout:reset() -- default placement; retain watches and expansion
-- At 80x24 with default placement:
layout:show_view('assembly')
local code = layout:win('assembly')
layout:show_view('source') -- real editable buffer, same code window
assert(code and layout:win('source') == code and not layout:win('assembly'))
```

Panel factories `module.new({id=view, session=session, layout=layout, refresh=refresh, ...})` return one `RdbgPanel` each. Owners: `source` + `sync` (.6), `disassembly` → assembly (.5), `variables` → locals/registers (.7), `memory` → memory (`rdbg_memory`), `watches` → watch (.8), `stack` → stack/threads (.9; Stack groups frames under per-thread headers, collapses consecutive frames outside `ctx.root` or without a source path into a toggleable `[External Code]` row, and lazily fetches other stopped threads into a panel-local cache, never the session stop cache), `breakpoints` (.10), `output` → output/repl (.11). Inject shared providers for paired views. `.4` supplies `table.new(opts)` to inspector providers: `:render(win, rows, ctx)`, `:row(line)`, `:dispose()`; provider owns requests, table owns expansion, selection, value diffs and scroll. Diff only consecutive stops in the same logical frame. Locals/Watch render VS-style `Name  Value  Type` (RdbgHeader, no trailing padding), `▸`/`▾` disclosure, changed values in RdbgChanged with a `●` gutter marker, types RdbgDim. Registers (`opts.grid`) render each register set as a collapsible group header (first open by default, state kept across stops; flat adapters get one group named after the scope) with plain values reflowed into a `name = value` grid sized to the window; compound registers stay expandable rows; cpsr/eflags/rflags get a decoded flags line.

Controller detaches old placements **before** attaching new ones. `:attach(win)` binds buffer and restores state, `:render(ctx)` is repeatable without focus or duplicate fetches, `:row(line)` resolves a 1-based buffer line or nil (the first cell on grid lines); inspector panels also expose `:row_at(line, col)` (0-based byte column) to resolve the Registers grid cell under the cursor/click — actions and controls prefer it when present. Stable row IDs are logical paths (root/expression, ancestor names and duplicate occurrence), not lines or variablesReference. Use exact address strings; normalize hex text only for comparison. Carry sparse disassembly locations forward only within a known mapping; leave unknown locations nil. Cursor sync uses cached indexes only.

`:detach()` invalidates attachment and pending UI work, preserving model and scroll even if the window already vanished. `:dispose()` releases owned resources, never user buffers. Check window validity, tab, buffer and attachment token on late callbacks. Hidden/closed debug tabs and inactive views have no visible window; detach, don't fetch or recreate on stops/exit. Keep collecting bounded output independently. Auto-show once at launch; explicit toggle restores. Visible exit keeps final snapshot until dismissal. Preserve origin and unsaved source through manual window/tab closure.

## Actions and chrome

`.13 actions.new({session=session, layout=layout, panels=panels, ...})` owns `:register(action)`, `:list()` (ordered RdbgAction array), `:dispatch(id,target?)` → `ok, reason?`. Init supplies handlers; duplicate IDs are errors. Derive missing target from focus/cursor. Re-resolve view/window and stable row ID at dispatch, reject stale targets, recheck `enabled(ctx,target)` and explain false results. A target may be outside debug windows (start/toggle). Keyboard and mouse use the same registry, not separate implementations.

- `workspace.toggle`, `workspace.hide`, `view.<id>` for every `types.views` entry, `view.next`, `view.prev`, `layout.move`, `layout.zoom`, `layout.reset`, `palette`, `help`, `return_to_pc`.
- `continue`, `pause` (focused running session only), `terminate`, `step_over`, `step_into`, `step_out`, `run_to_cursor`, `evaluate`, `repl.toggle`, `output.input`, `breakpoint.toggle`, `breakpoint.clear`.
- `assembly.prev` (`[a`), `assembly.next` (`]a`) load adjoining instruction ranges in paused Assembly only. Preserve the browsed instruction, execution and frame selection; refresh cached source matches after extending the model.
- `memory.inspect` (`m` in Locals, Watch and Registers) reads only a current row's opaque `data.memoryReference` when paused with `supportsReadMemoryRequest`. `memory.previous` / `memory.next` (`[m` / `]m`) page by signed byte offset from that reference. Keep one read-only 128-byte page; show the exact returned base plus relative hex offsets, `??` for unreadable bytes. Never reuse a reference across generations.
- `row.open` (inspect/select/jump), `row.expand`, `row.collapse`, `row.set`, `row.yank` (`y` in Locals/Watch/Registers: value to `"` and `+`), `watch.add`, `watch.edit`, `watch.delete`, `breakpoint.enable`, `breakpoint.delete`, `breakpoint.edit` (source line or source Breakpoints row; condition/hit count/log message limited to advertised capabilities once initialized; refused while run-to-cursor owns breakpoints; cancel changes nothing, empty input clears a field, disabled breakpoints stay disabled)., `breakpoint.data` (Locals/Watch value row → `dataBreakpointInfo`; offer only reported access types; Breakpoints owns the per-run `setDataBreakpoints` list and drops it when the run ends or restarts, since data IDs never outlive their session).

```lua
-- Inside step_over.enabled after checking paused state:
if target.view == 'assembly' and not ctx.capabilities.supportsSteppingGranularity then
  return false, 'Adapter does not support instruction stepping' -- no source fallback
end
```

`keys.new(opts)` exposes `:specs()` for cutover and `:attach(buf,view)` for tool-local mappings; `:dispose()` removes owned bindings. F5/S-F5 continue/terminate, F6 pause, F9 contextual breakpoint, F10/F11 contextual over/into, S-F11 out, C-F10 source run-to-cursor. Preserve leader-d workflows (u toggle, e eval, r REPL, D clear), audit palette shortcut first. Tool normal mode only: Tab/S-Tab cycle, q hide, g? help, Enter open, h/l tree, s set, i/e/d watches, B data breakpoint (Locals/Watch), t/d/e breakpoints; K docs only on instructions. Keep native j/k, source maps, config.navigate and terminal escape.

`.20 controls.new({actions=actions, layout=layout, panels=panels})` owns `:footer(width)`, `:help()`, `:palette()`, `:click(target)` and `:dispose()`. One focused-pane footer, up to five enabled shortcuts plus `g? more` when space permits (Source uses the global palette shortcut instead), no global chrome. `:hint(width)` returns the escaped footer for the focused pane (nil elsewhere); when `rdbg.statusline` has installed a provider (lualine), controls only signal `User RdbgHint` and the provider renders that single row instead of window-local writes. Layout renders icon tabs with a `▎` on each selected view and a right-aligned session status in the code pane; controls routes label clicks to `view.<id>` and disclosure/frame/value clicks to row actions using clicked window, line and byte column, without swallowing native drag/resize. Palette includes shortcuts, disabled reasons and destination chooser; restore focus on cancel.

`.12` style contract: scratch filetypes `rdbg_<view>` (except real source, `dap-disassembly` for assembly docs, and native terminal/REPL types). Groups `Rdbg` + `TabActive`, `TabInactive`, `Source`, `PC`, `FrameSelected`, `Dim`, `Header`, `Status`, `Changed`, `Type`, `Selected`, `BreakpointDisabled`, `BreakpointPending`, `BreakpointRejected`, `Exit`, `Error`. Groove defines colors; composition installs default links respectively to `WinBar`, `WinBarNC`, `CursorLine`, `DiagnosticWarn`, `DiagnosticOk`, `Comment`, `Title`, `StatusLine`, `DiffChange`, `Type`, `Visual`, `Comment`, `DiagnosticWarn`, `DiagnosticError`, `DiagnosticInfo`, `DiagnosticError`. Pair color with text markers.

## Offline tests

From checkout root: `nvim --headless --clean -l tests/rdbg/contract.lua` or `sh tests/run.sh`. Each test uses `local H = dofile('tests/rdbg/helpers.lua')` then `H.run(function() ... end)`. `H.load('rdbg.types')` checks checkout provenance. `H.fake()` provides `dap`, `:session()`, `:expect(command,args?)`, `log`, `:reply(log_index,body,err?)`, `:event(session,name,body)` and `:deliver(queue_index)`; manual delivery replaces transport scheduling, not nvim-dap internal handlers. See smoke test. Put opt-in adapter tests only in `tests/rdbg-live/`.
