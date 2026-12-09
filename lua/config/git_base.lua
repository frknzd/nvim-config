-- Shared "review base" for stacked branches.
--
-- Diffview (<leader>gvp / <leader>gvl) and gitsigns (<leader>ghp) pick the
-- parent branch here, so you choose it once and every view uses the same one.
-- The picker puts the closest ancestor branch first, so <CR> usually works.
local M = {}

---@param args string[]
---@param cwd string?
---@return string? stdout, string? err
local function git(args, cwd)
  local cmd = vim.list_extend({ "git" }, args)
  local r = vim.system(cmd, { text = true, cwd = cwd }):wait()
  if r.code ~= 0 then
    return nil, vim.trim(r.stderr or "")
  end
  return vim.trim(r.stdout or "")
end

---@param cwd string?
---@return string?
function M.toplevel(cwd)
  return (git({ "rev-parse", "--show-toplevel" }, cwd))
end

--- Most recently picked base per repository (toplevel -> ref).
---@type table<string, string>
M.selected = {}

--- Nearest branch below HEAD on the first-parent chain, i.e. the branch this
--- one is stacked on. Prefers the local branch name over origin/<name>.
---@param cwd string?
---@return string?
function M.guess_parent(cwd)
  local current = git({ "branch", "--show-current" }, cwd) or ""
  local out = git({
    "log", "--first-parent", "-n", "300", "--format=%D",
    "--decorate-refs=refs/heads/", "--decorate-refs=refs/remotes/origin/", "HEAD",
  }, cwd)
  if not out then
    return nil
  end
  for line in vim.gsplit(out, "\n", { plain = true }) do
    local locals, remotes = {}, {}
    for ref in vim.gsplit(line, ",%s*") do
      ref = vim.trim((ref:gsub("^HEAD %-> ", "")))
      if ref ~= "" and ref ~= current and ref ~= "origin/" .. current and ref ~= "origin/HEAD" then
        table.insert(vim.startswith(ref, "origin/") and remotes or locals, ref)
      end
    end
    if locals[1] or remotes[1] then
      return locals[1] or remotes[1]
    end
  end
end

---@param cwd string?
---@return string[] refs, string? parent
local function candidates(cwd)
  local current = git({ "branch", "--show-current" }, cwd) or ""
  local parent = M.guess_parent(cwd)
  local top = M.toplevel(cwd)
  local last = top and M.selected[top]

  local refs, seen = {}, {}
  local function add(ref)
    if ref and ref ~= "" and ref ~= current and not seen[ref] then
      seen[ref] = true
      refs[#refs + 1] = ref
    end
  end
  add(parent)
  add(last)
  local out = git({ "for-each-ref", "--sort=-committerdate", "--count=40", "--format=%(refname:short)", "refs/heads/" }, cwd)
  for ref in vim.gsplit(out or "", "\n", { plain = true }) do
    add(ref)
  end
  add("origin/HEAD")
  return refs, parent
end

--- Ask for the base ref and call `cb(ref)` with it (not called on cancel).
---@param cb fun(ref: string)
---@param cwd string?
function M.pick(cb, cwd)
  local top = M.toplevel(cwd)
  if not top then
    vim.notify("Not inside a git repository", vim.log.levels.WARN)
    return
  end
  local refs, parent = candidates(cwd)
  local last = M.selected[top]
  vim.ui.select(refs, {
    prompt = "Stack base",
    format_item = function(ref)
      local tags = {}
      if ref == parent then
        tags[#tags + 1] = "stack parent"
      end
      if ref == last then
        tags[#tags + 1] = "last used"
      end
      return #tags > 0 and ("%s  (%s)"):format(ref, table.concat(tags, ", ")) or ref
    end,
  }, function(ref)
    if not ref then
      return
    end
    M.selected[top] = ref
    cb(ref)
  end)
end

--- Commit where HEAD branched off `ref` (what `ref...HEAD` diffs against).
---@param ref string
---@param cwd string?
---@return string? sha, string? err
function M.merge_base(ref, cwd)
  return git({ "merge-base", "HEAD", ref }, cwd)
end

return M
