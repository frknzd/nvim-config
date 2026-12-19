-- Instruction docs for assembly buffers, like the hover tooltips on godbolt.org (K).
--
-- Uses Compiler Explorer's own documentation tables (lib/asm-docs/generated/asm-docs-<arch>.ts in
-- github.com/compiler-explorer/compiler-explorer), downloaded once per architecture from GitHub,
-- parsed into stdpath("cache")/asmdoc/<arch>.json and refreshed in the background after 30 days.
-- Lookups are local: no request per instruction and no traffic to godbolt.org at all.
local M = {}

local SOURCE = "https://raw.githubusercontent.com/compiler-explorer/compiler-explorer/main/lib/asm-docs/generated/asm-docs-%s.ts"
local MAX_AGE = 30 * 24 * 60 * 60
local dir = vim.fs.joinpath(vim.fn.stdpath("cache"), "asmdoc")

---@class asmdoc.Doc
---@field html? string
---@field tooltip? string
---@field url? string

---@type table<string, table<string, asmdoc.Doc>> arch -> OPCODE -> doc
local tables = {}
---@type table<string, fun(ok: boolean)[]> arch -> callbacks waiting for a download
local downloading = {}

-- Prefixes that come before the real mnemonic (x86).
local prefixes = { lock = true, rep = true, repe = true, repz = true, repne = true, repnz = true, notrack = true }

local function index_path(arch)
  return vim.fs.joinpath(dir, arch .. ".json")
end

--- Compiler Explorer's instruction-set id for this buffer: b:asmdoc_arch, g:asmdoc_arch, else the host CPU.
---@param buf integer
function M.arch(buf)
  local arch = vim.b[buf].asmdoc_arch or vim.g.asmdoc_arch
  if arch then
    return arch
  end
  local machine = vim.uv.os_uname().machine
  if machine == "arm64" or machine == "aarch64" then
    return "aarch64"
  elseif machine:match("^arm") then
    return "arm32"
  elseif machine:match("riscv") then
    return "riscv64"
  end
  return "amd64"
end

--- Parse a generated asm-docs-<arch>.ts: runs of `case "OP":` followed by `return { <json> };`.
---@param ts string
---@return table<string, asmdoc.Doc>
function M.parse_ts(ts)
  local docs, names, body = {}, {}, nil
  for line in vim.gsplit(ts, "\n", { plain = true }) do
    if body then
      if line:match("^%s*};%s*$") then
        body[#body + 1] = "}"
        local ok, doc = pcall(vim.json.decode, table.concat(body, "\n"))
        if ok and type(doc) == "table" then
          for _, name in ipairs(names) do
            docs[name] = { html = doc.html, tooltip = doc.tooltip, url = doc.url }
          end
        end
        names, body = {}, nil
      else
        body[#body + 1] = line
      end
    else
      local name = line:match('^%s*case "(.-)":%s*$')
      if name then
        names[#names + 1] = name:upper()
      elseif line:match("^%s*return {%s*$") and #names > 0 then
        body = { "{" }
      end
    end
  end
  return docs
end

local function read_index(arch)
  local fd = io.open(index_path(arch), "r")
  if not fd then
    return nil
  end
  local ok, data = pcall(vim.json.decode, fd:read("*a"))
  fd:close()
  return ok and type(data) == "table" and next(data) and data or nil
end

--- Download and index one architecture. Concurrent callers share a single request.
---@param arch string
---@param cb? fun(ok: boolean)
local function download(arch, cb)
  if downloading[arch] then
    table.insert(downloading[arch], cb)
    return
  end
  downloading[arch] = { cb }
  local function done(ok)
    local cbs = downloading[arch]
    downloading[arch] = nil
    for _, f in ipairs(cbs) do
      f(ok)
    end
  end
  vim.system(
    { "curl", "-fsSL", "-m", "60", SOURCE:format(arch) },
    { text = true },
    vim.schedule_wrap(function(res)
      if res.code ~= 0 then
        return done(false)
      end
      local docs = M.parse_ts(res.stdout or "")
      if not next(docs) then
        return done(false)
      end
      tables[arch] = docs
      vim.fn.mkdir(dir, "p")
      local fd = io.open(index_path(arch), "w")
      if fd then
        fd:write(vim.json.encode(docs))
        fd:close()
      end
      done(true)
    end)
  )
end

--- Table for `arch`: memory, else the cached index (refreshed in the background when stale),
--- else a download. `cb` gets the table or nil.
---@param arch string
---@param cb fun(docs: table<string, asmdoc.Doc>|nil)
function M.load(arch, cb)
  if tables[arch] then
    return cb(tables[arch])
  end
  local docs = read_index(arch)
  if docs then
    tables[arch] = docs
    local stat = vim.uv.fs_stat(index_path(arch))
    if stat and os.time() - stat.mtime.sec > MAX_AGE then
      download(arch) -- keep using the old table meanwhile
    end
    return cb(docs)
  end
  download(arch, function(ok)
    cb(ok and tables[arch] or nil)
  end)
end

local arm_conditions = {
  EQ = "equal", NE = "not equal", CS = "carry set", CC = "carry clear", MI = "negative",
  PL = "positive or zero", VS = "overflow", VC = "no overflow", HI = "unsigned higher",
  LS = "unsigned lower or same", GE = "signed greater than or equal", LT = "signed less than",
  GT = "signed greater than", LE = "signed less than or equal", AL = "always",
}
local att_aliases = { CBTW = "CBW", CWTL = "CWDE", CLTQ = "CDQE", CWTD = "CWD", CLTD = "CDQ", CQTO = "CQO", MOVSLQ = "MOVSXD" }

--- Find the doc for `op` the way Compiler Explorer does (lib/asm-docs/{arm,amd64}.ts).
---@param docs table<string, asmdoc.Doc>
---@param arch string
---@param op string
---@return asmdoc.Doc|nil
function M.lookup(docs, arch, op)
  local up = op:upper()
  if arch == "amd64" then
    if att_aliases[up] then
      return docs[att_aliases[up]]
    elseif up:match("^MOVZ[BW][WLQ]$") then
      return docs.MOVZX
    elseif up:match("^MOVS[BW][WLQ]$") then
      return docs.MOVSX
    end
    if docs[up] then
      return docs[up]
    end
    -- AT&T size suffix: movl, addq, movabsq, cvtsi2sdl, ...
    local base = up:match("^(%u[%u%d]-)ABS[BLQW]?$") or up:match("^(%u[%u%d]-)[BLQW]$")
    return base and docs[base] or nil
  end
  if docs[up] then
    return docs[up]
  end
  if arch == "aarch64" or arch == "arm32" then
    -- Conditional forms without a page of their own (e.g. ADDEQ on arm32).
    local base, cond = up:match("^(%u-)(%u%u)$")
    if base and base ~= "" and arm_conditions[cond] and docs[base] then
      local d = docs[base]
      local prefix = "If " .. arm_conditions[cond] .. ": "
      return { html = prefix .. (d.html or ""), tooltip = prefix .. (d.tooltip or ""), url = d.url }
    end
  end
end

--- The mnemonic on an assembly line, or nil for labels, comments and source lines.
---@param line string
---@param ft string
---@return string|nil
function M.mnemonic(line, ft)
  local text = line
  if ft == "dap-disassembly" then
    -- nvim-dap-disasm: " <address>:\t<bytes>\t<instruction>" (columns are tab separated).
    text = line:match("([^\t]*)$") or line
  else
    -- objdump: "  1000008f8: \tadds w8, w0, w1" (address optional).
    text = text:gsub("^%s*0?x?%x+:", "")
  end
  text = text:gsub("^%s+", "")
  if text == "" or text:match("^[;#/<]") or text:match("^[%w_.$@]+:%s*$") then
    return nil
  end
  local words = vim.split(text, "%s+", { trimempty = true })
  local i = 1
  while words[i] and prefixes[words[i]:lower()] do
    i = i + 1
  end
  local op = words[i] or words[1]
  if not op or not op:match("^%a[%w.]*$") then
    return nil
  end
  return op:lower()
end

local function html_to_markdown(html)
  local s = html
  s = s:gsub("<syntax>(.-)</syntax>", "`%1`")
  s = s:gsub("<code>(.-)</code>", "`%1`")
  s = s:gsub("<b>(.-)</b>", "**%1**"):gsub("<strong>(.-)</strong>", "**%1**")
  s = s:gsub("<br%s*/?>", "\n")
  s = s:gsub("<li>", "\n- ")
  s = s:gsub("</?p>", "\n\n"):gsub("</?[uo]l>", "\n"):gsub("</?pre>", "\n")
  s = s:gsub("<[^>]+>", "")
  s = s:gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&quot;", '"'):gsub("&#39;", "'"):gsub("&nbsp;", " ")
  s = s:gsub("&amp;", "&")
  s = s:gsub("[ \t]+\n", "\n"):gsub("\n\n\n+", "\n\n")
  return vim.trim(s)
end

---@param op string
---@param arch string
---@param doc asmdoc.Doc
local function show(op, arch, doc)
  local lines = { "# " .. op:upper() .. "  `" .. arch .. "`", "" }
  vim.list_extend(lines, vim.split(html_to_markdown(doc.html or doc.tooltip or ""), "\n"))
  if doc.url then
    vim.list_extend(lines, { "", "[Reference](" .. doc.url .. ")" })
  end
  vim.lsp.util.open_floating_preview(lines, "markdown", {
    border = require("config.popup").border(),
    focus_id = "asmdoc",
    max_width = 90,
    max_height = 25,
  })
end

--- Show docs for the instruction on the cursor line.
function M.hover()
  local buf = vim.api.nvim_get_current_buf()
  local op = M.mnemonic(vim.api.nvim_get_current_line(), vim.bo[buf].filetype)
  if not op then
    vim.notify("No instruction on this line", vim.log.levels.INFO, { title = "asmdoc" })
    return
  end
  local arch = M.arch(buf)
  if not tables[arch] and not vim.uv.fs_stat(index_path(arch)) then
    vim.notify("Downloading " .. arch .. " instruction docs…", vim.log.levels.INFO, { title = "asmdoc" })
  end
  M.load(arch, function(docs)
    if not docs then
      vim.notify("Could not download " .. arch .. " docs (offline?)", vim.log.levels.WARN, { title = "asmdoc" })
      return
    end
    local doc = M.lookup(docs, arch, op)
    if not doc then
      vim.notify("No documentation for `" .. op .. "` (" .. arch .. ")", vim.log.levels.INFO, { title = "asmdoc" })
    elseif vim.api.nvim_get_current_buf() == buf then
      show(op, arch, doc)
    end
  end)
end

---@param opts? { filetypes?: string[], key?: string }
function M.setup(opts)
  opts = opts or {}
  local key = opts.key or "K"
  vim.api.nvim_create_autocmd("FileType", {
    group = vim.api.nvim_create_augroup("asmdoc", { clear = true }),
    pattern = opts.filetypes or { "asm", "dap-disassembly" },
    callback = function(ev)
      vim.keymap.set("n", key, M.hover, { buffer = ev.buf, desc = "Instruction Docs (godbolt)" })
      -- Warm the table as soon as an asm view opens, so the first K is instant.
      M.load(M.arch(ev.buf), function() end)
    end,
  })
end

return M
