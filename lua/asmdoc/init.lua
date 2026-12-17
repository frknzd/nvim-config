-- Instruction docs for assembly buffers, like the hover tooltips on godbolt.org.
-- Looks up the mnemonic on the cursor line through Compiler Explorer's public API
-- (GET https://godbolt.org/api/asm/<arch>/<opcode>) and shows it in a hover float.
-- Answers are cached in memory and in stdpath("cache")/asmdoc.json, so repeat lookups work offline.
local M = {}

local API = "https://godbolt.org/api/asm/%s/%s"
local cache_file = vim.fs.joinpath(vim.fn.stdpath("cache"), "asmdoc.json")

---@class asmdoc.Doc
---@field html string
---@field tooltip? string
---@field url? string

---@type table<string, asmdoc.Doc|false>|nil key "<arch>/<opcode>"; false = unknown opcode (memory only)
local cache
local pending = {} ---@type table<string, boolean>

-- Prefixes that come before the real mnemonic (x86).
local prefixes = { lock = true, rep = true, repe = true, repz = true, repne = true, repnz = true, notrack = true }

local function load_cache()
  if cache then
    return cache
  end
  cache = {}
  local fd = io.open(cache_file, "r")
  if fd then
    local ok, data = pcall(vim.json.decode, fd:read("*a"))
    fd:close()
    if ok and type(data) == "table" then
      cache = data
    end
  end
  return cache
end

local function save_cache()
  local out = {}
  for k, v in pairs(cache or {}) do
    if v then
      out[k] = v
    end
  end
  vim.fn.mkdir(vim.fs.dirname(cache_file), "p")
  local fd = io.open(cache_file, "w")
  if fd then
    fd:write(vim.json.encode(out))
    fd:close()
  end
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
    border = "rounded",
    focus_id = "asmdoc",
    max_width = 90,
    max_height = 25,
  })
end

---@param op string
---@param arch string
---@param cb fun(doc: asmdoc.Doc|nil, err: string|nil)
function M.fetch(op, arch, cb)
  local key = arch .. "/" .. op
  local c = load_cache()
  if c[key] ~= nil then
    return cb(c[key] or nil, c[key] == false and ("no documentation for `" .. op .. "` (" .. arch .. ")") or nil)
  end
  if pending[key] then
    return
  end
  pending[key] = true
  vim.system(
    { "curl", "-sS", "-m", "10", "-H", "Accept: application/json", API:format(arch, op) },
    { text = true },
    vim.schedule_wrap(function(res)
      pending[key] = nil
      if res.code ~= 0 then
        return cb(nil, "request failed: " .. vim.trim(res.stderr or ""))
      end
      local ok, data = pcall(vim.json.decode, res.stdout)
      if not ok or type(data) ~= "table" then
        return cb(nil, "unexpected response from godbolt.org")
      end
      if data.error or not (data.html or data.tooltip) then
        c[key] = false
        return cb(nil, "no documentation for `" .. op .. "` (" .. arch .. ")")
      end
      c[key] = { html = data.html, tooltip = data.tooltip, url = data.url }
      save_cache()
      cb(c[key])
    end)
  )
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
  M.fetch(op, arch, function(doc, err)
    if not doc then
      vim.notify(err, vim.log.levels.WARN, { title = "asmdoc" })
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
    end,
  })
end

return M
