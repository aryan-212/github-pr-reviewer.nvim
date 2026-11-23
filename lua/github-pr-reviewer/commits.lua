local M = {}
local workspace = require("github-pr-reviewer.workspace")
local state
local request = 0
local progress = {}
local progress_pr

function M.is_active()
  return state ~= nil and vim.api.nvim_get_current_tabpage() == state.tab
end

function M.current()
  return M.is_active() and state or nil
end

local function git(args, root)
  local command = { "git" }
  if root then vim.list_extend(command, { "-C", root }) end
  vim.list_extend(command, args)
  local result = vim.system(command, { text = true }):wait()
  if result.code ~= 0 then error(vim.trim(result.stderr or "Git command failed")) end
  return result.stdout
end

local function lines(text)
  if text == "" then return {} end
  return vim.split(text:gsub("\n$", ""), "\n", { plain = true })
end

function M.attach(buf, sidebar)
  local function map(key, callback, desc)
    vim.keymap.set("n", key, callback, { buffer = buf, silent = true, desc = desc })
  end
  map("<localleader>cn", function() M.step(1) end, "Next PR commit")
  map("<localleader>cp", function() M.step(-1) end, "Previous PR commit")
  map("c", M.open, "Choose PR commit")
  if not sidebar then
    map("q", M.close, "Return to full PR review")
  end
end

function M.close()
  request = request + 1
  if not state then return end
  local checkout = state.checkout
  state = nil
  require("github-pr-reviewer")._close_commit_view()
  workspace.clear_views(checkout)
end

local function show(commits, index, head)
  local commit = commits[index]
  local ok, parent, files, root, checkout, pr_base = pcall(function()
    local root = state and state.root or workspace.source_root(vim.fn.getcwd())
      or vim.trim(git({ "rev-parse", "--show-toplevel" }))
    local base = vim.trim(git({ "rev-parse", commit.sha .. "^1" }, root))
    local checkout = workspace.ensure(root, head)
    local base_ok, pr_base = pcall(git, { "merge-base", head, "origin/" .. (vim.g.pr_review_base_branch or "main") }, root)
    if not base_ok then pr_base = git({ "rev-parse", commits[1].sha .. "^1" }, root) end
    local output = git({ "diff", "--name-status", "--no-renames", "-z", base, commit.sha, "--" }, root)
    local fields = vim.split(output, "\0", { plain = true, trimempty = true })
    local changed = {}
    for i = 1, #fields, 2 do
      local path = fields[i + 1]
      table.insert(changed, { status = fields[i], path = path, viewed = progress[commit.sha][path] or false,
        stats = { additions = 0, modifications = 0, deletions = 0 } })
    end
    return base, changed, root, checkout, vim.trim(pr_base)
  end)
  if not ok then
    vim.notify("Cannot load commit (try :PRRefresh): " .. parent, vim.log.levels.ERROR)
    return
  end
  local previous = state
  workspace.clear_views(checkout)
  state = { tab = vim.api.nvim_get_current_tabpage(), commits = commits, index = index,
    sha = commit.sha, parent = parent, root = root, head = head, checkout = checkout, pr_base = pr_base,
    subject = commit.commit.message:match("[^\n]+") or "", files = files, viewed = progress[commit.sha] }
  local shown, err = pcall(require("github-pr-reviewer")._show_commit, state)
  if not shown then
    state = previous
    vim.notify("Cannot open commit review: " .. err, vim.log.levels.ERROR)
  end
end

function M.step(delta)
  if not M.is_active() then
    vim.notify("Open commit mode with :PRReviewCommits", vim.log.levels.WARN)
    return
  end
  local index = state.index + delta
  if index >= 1 and index <= #state.commits then show(state.commits, index, state.head) end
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
  local function list_commits(head)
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
        if progress_pr ~= pr then progress, progress_pr = {}, pr end
        for _, commit in ipairs(commits) do progress[commit.sha] = progress[commit.sha] or {} end
        vim.ui.select(commits, { prompt = "Review a PR commit:", format_item = function(item)
          return item.sha:sub(1, 8) .. " " .. (item.commit.message:match("[^\n]+") or "")
        end }, function(choice, index)
          if choice and token == request and pr == vim.g.pr_review_number and cwd == vim.fn.getcwd() then
            show(commits, index, head)
          end
        end)
      end)
    end)
  end
  vim.system({ "gh", "pr", "view", tostring(pr), "--json", "headRefOid", "--jq", ".headRefOid" },
    { text = true }, function(result)
      vim.schedule(function()
        if token ~= request or pr ~= vim.g.pr_review_number or cwd ~= vim.fn.getcwd() then return end
        local head = vim.trim(result.stdout or "")
        if result.code ~= 0 or #head ~= 40 or not head:match("^%x+$") then
          vim.notify("Failed to read PR head: " .. (result.stderr or "invalid commit SHA"), vim.log.levels.ERROR)
          return
        end
        list_commits(head)
      end)
    end)
end

return M
