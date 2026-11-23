local M = {}
local state
local request = 0

function M.is_active()
  return state ~= nil and vim.api.nvim_get_current_tabpage() == state.tab
end

local function git(args)
  local command = { "git" }
  vim.list_extend(command, args)
  local result = vim.system(command, { text = true }):wait()
  if result.code ~= 0 then
    error(vim.trim(result.stderr or "Git command failed"))
  end
  return result.stdout
end

local function lines(text)
  if text == "" then return {} end
  return vim.split(text:gsub("\n$", ""), "\n", { plain = true })
end

local function buffer(name, content, path)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(buf, name .. "?buffer=" .. buf)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, content)
  vim.bo[buf].filetype = path and vim.filetype.match({ filename = path }) or ""
  vim.bo[buf].modifiable = false
  vim.b[buf].pr_commit_view = true
  table.insert(state.buffers, buf)
  return buf
end

function M.close()
  request = request + 1
  local old = state
  state = nil
  if not old then return end
  if vim.api.nvim_tabpage_is_valid(old.tab) then
    vim.api.nvim_set_current_tabpage(old.tab)
    if #vim.api.nvim_list_tabpages() > 1 then
      vim.cmd("tabclose")
    else
      vim.cmd("only")
      vim.cmd("enew")
    end
  end
  for _, buf in ipairs(old.buffers) do
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_delete(buf, { force = true })
    end
  end
  if vim.api.nvim_tabpage_is_valid(old.previous_tab) then
    vim.api.nvim_set_current_tabpage(old.previous_tab)
  end
end

local function list_is_visible()
  return state and state.list_win and vim.api.nvim_win_is_valid(state.list_win)
end

function M.toggle_files()
  if not M.is_active() then return end
  if list_is_visible() then
    state.list_width = vim.api.nvim_win_get_width(state.list_win)
    vim.api.nvim_win_close(state.list_win, true)
    state.list_win = nil
  else
    if not vim.api.nvim_win_is_valid(state.left_win) then return end
    vim.api.nvim_set_current_win(state.left_win)
    vim.cmd("topleft vsplit")
    state.list_win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(state.list_win, state.list_buf)
    vim.api.nvim_win_set_width(state.list_win,
      state.list_width or require("github-pr-reviewer").config.review_buffer.width)
    if state.file_index then
      vim.api.nvim_win_set_cursor(state.list_win, { state.file_index + 5, 0 })
    end
  end
end

function M.focus_files()
  if not M.is_active() then return end
  if not list_is_visible() then M.toggle_files() end
  if list_is_visible() then vim.api.nvim_set_current_win(state.list_win) end
end

local function mappings(buf)
  local config = require("github-pr-reviewer").config
  local function map(key, callback, desc)
    vim.keymap.set("n", key, callback, { buffer = buf, silent = true, desc = desc })
  end
  map("<localleader>cn", function() M.step(1) end, "Next PR commit")
  map("<localleader>cp", function() M.step(-1) end, "Previous PR commit")
  map("c", M.open, "Choose PR commit")
  map("q", M.close, "Return to full PR review")
  map(config.next_file_key, function() M.file(1) end, "Next commit file")
  map(config.prev_file_key, function() M.file(-1) end, "Previous commit file")
  map(config.next_hunk_key, function() vim.cmd("normal! ]c") end, "Next hunk")
  map(config.prev_hunk_key, function() vim.cmd("normal! [c") end, "Previous hunk")
  map(config.review_buffer.toggle_key, M.toggle_files, "Toggle commit file list")
end

function M.file(delta)
  if not M.is_active() or #state.files == 0 then return end
  for _, win in ipairs({ state.left_win, state.right_win }) do
    if not vim.api.nvim_win_is_valid(win) then
      vim.notify("Commit layout was closed; use c to choose the commit again", vim.log.levels.WARN)
      return
    end
  end
  local index = ((state.file_index or 1) - 1 + delta) % #state.files + 1
  local file = state.files[index]
  -- Renames are deliberately represented as deletion + addition, so paths are exact.
  local ok, before, after = pcall(function()
    return file.status == "A" and {} or lines(git({ "show", state.parent .. ":" .. file.path })),
      file.status == "D" and {} or lines(git({ "show", state.sha .. ":" .. file.path }))
  end)
  if not ok then
    vim.notify("Cannot load commit file: " .. before, vim.log.levels.ERROR)
    return
  end
  state.file_index = index
  local old_buffers = state.file_buffers or {}
  local left = buffer("pr-commit://" .. state.parent .. "/before/" .. file.path, before, file.path)
  local right = buffer("pr-commit://" .. state.sha .. "/after/" .. file.path, after, file.path)
  state.file_buffers = { left, right }
  for i, win in ipairs({ state.left_win, state.right_win }) do
    vim.api.nvim_win_set_buf(win, state.file_buffers[i])
    vim.api.nvim_win_call(win, function()
      vim.cmd("diffthis")
      vim.wo.foldenable = false
    end)
    mappings(state.file_buffers[i])
  end
  for _, buf in ipairs(old_buffers) do
    if vim.api.nvim_buf_is_valid(buf) then vim.api.nvim_buf_delete(buf, { force = true }) end
  end
  if list_is_visible() then
    vim.api.nvim_win_set_cursor(state.list_win, { index + 5, 0 })
  end
  vim.api.nvim_set_current_win(state.right_win)
  vim.cmd("diffupdate")
  vim.cmd("normal! gg]c")
end

local function show(commits, index)
  local commit = commits[index]
  local ok, parent, files = pcall(function()
    local base = vim.trim(git({ "rev-parse", commit.sha .. "^1" }))
    local output = git({ "diff", "--name-status", "--no-renames", "-z", base, commit.sha, "--" })
    local fields = vim.split(output, "\0", { plain = true, trimempty = true })
    local changed = {}
    for i = 1, #fields, 2 do
      table.insert(changed, { status = fields[i], path = fields[i + 1] })
    end
    return base, changed
  end)
  if not ok then
    vim.notify("Cannot load commit (try :PRRefresh): " .. parent, vim.log.levels.ERROR)
    return
  end
  local hide_files = state and not list_is_visible()
  M.close()
  local previous_tab = vim.api.nvim_get_current_tabpage()
  vim.cmd("tabnew")
  state = { tab = vim.api.nvim_get_current_tabpage(), previous_tab = previous_tab,
    commits = commits, index = index, sha = commit.sha, parent = parent, files = files, buffers = {} }
  local list = { string.format("Commit %d/%d: %s", index, #commits, commit.sha:sub(1, 8)),
    (commit.commit.message:match("[^\n]+") or ""),
    "<localleader>cp / <localleader>cn: prev/next commit | c: choose", "q: full PR | <CR>: open file", "" }
  for _, file in ipairs(files) do table.insert(list, file.status .. "  " .. file.path:gsub("\n", "\\n")) end
  if #files == 0 then table.insert(list, "(No file changes against first parent)") end
  local list_buf = buffer("pr-commit://files/" .. commit.sha, list)
  state.list_buf = list_buf
  vim.api.nvim_win_set_buf(0, list_buf)
  state.list_win = vim.api.nvim_get_current_win()
  vim.cmd("rightbelow vnew")
  state.left_win = vim.api.nvim_get_current_win()
  vim.cmd("rightbelow vnew")
  state.right_win = vim.api.nvim_get_current_win()
  mappings(list_buf)
  vim.keymap.set("n", "<CR>", function()
    local selected = vim.api.nvim_win_get_cursor(state.list_win)[1] - 5
    if state.files[selected] then
      state.file_index = selected
      M.file(0)
    end
  end, { buffer = list_buf, silent = true })
  M.file(0)
  if #files == 0 then vim.api.nvim_set_current_win(state.list_win) end
  if hide_files then M.toggle_files() end
end

function M.step(delta)
  if not M.is_active() then
    vim.notify("Open commit mode with :PRReviewCommits", vim.log.levels.WARN)
    return
  end
  local index = state.index + delta
  if index >= 1 and index <= #state.commits then show(state.commits, index) end
end

function M.open()
  local pr = vim.g.pr_review_number
  if not pr then
    vim.notify("Not in PR review mode", vim.log.levels.WARN)
    return
  end
  request = request + 1
  local token, cwd = request, vim.fn.getcwd()
  -- The PR endpoint includes fork commits and paginates beyond the first 30.
  vim.system({ "gh", "api", "--paginate", "repos/{owner}/{repo}/pulls/" .. pr .. "/commits",
    "--jq", ".[] | {sha: .sha, commit: {message: .commit.message}} | @json" }, { text = true }, function(result)
    vim.schedule(function()
      if token ~= request or pr ~= vim.g.pr_review_number or cwd ~= vim.fn.getcwd() then return end
      if result.code ~= 0 then
        vim.notify("Failed to list PR commits: " .. (result.stderr or ""), vim.log.levels.ERROR)
        return
      end
      local ok, commits = pcall(function()
        local entries = {}
        for _, line in ipairs(lines(result.stdout)) do
          local entry = vim.json.decode(line)
          assert(type(entry.sha) == "string" and entry.sha:match("^%x+$") and #entry.sha == 40,
            "Invalid commit SHA")
          assert(type(entry.commit.message) == "string", "Invalid commit message")
          table.insert(entries, entry)
        end
        return entries
      end)
      if not ok then
        vim.notify("Failed to parse PR commits: " .. commits, vim.log.levels.ERROR)
        return
      end
      if #commits == 0 then
        vim.notify("No commits in this PR", vim.log.levels.INFO)
        return
      end
      vim.ui.select(commits, { prompt = "Review a PR commit:", format_item = function(item)
        return item.sha:sub(1, 8) .. " " .. (item.commit.message:match("[^\n]+") or "")
      end }, function(choice, index)
        if choice and token == request and pr == vim.g.pr_review_number and cwd == vim.fn.getcwd() then
          show(commits, index)
        end
      end)
    end)
  end)
end

return M
