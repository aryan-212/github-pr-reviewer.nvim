-- Run from the repository: nvim --headless -u NONE -i NONE -l tests/commits.lua
vim.opt.rtp:append(vim.fn.getcwd())
local root = vim.fn.tempname()
vim.fn.mkdir(root, "p")
local original_cwd = vim.fn.getcwd()
local system = vim.system
local select = vim.ui.select
local notify = vim.notify
local notifications = {}
vim.notify = function(message) table.insert(notifications, message) end
local commits = require("github-pr-reviewer.commits")
local function run(args)
  local result = system(args, { text = true }):wait()
  assert(result.code == 0, result.stderr)
  return vim.trim(result.stdout)
end
local function git(...)
  return run(vim.list_extend({ "git" }, { ... }))
end
local function write(path, text)
  vim.fn.writefile(text, path)
end
local function check_buffer(part, expected)
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local buf = vim.api.nvim_win_get_buf(win)
    if vim.api.nvim_buf_get_name(buf):find(part, 1, true) then
      assert(vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), expected),
        vim.inspect({ part, vim.api.nvim_buf_get_lines(buf, 0, -1, false), expected }))
      assert(not vim.bo[buf].modifiable)
      return buf
    end
  end
  error("Missing buffer: " .. part)
end
local ok, err = xpcall(function()
  vim.cmd.cd(root)
  git("init", "-q")
  git("config", "user.email", "test@example.com")
  git("config", "user.name", "Test")
  write("shared.txt", { "base" })
  write("removed.txt", { "remove me" })
  write("old name.txt", { "renamed content" })
  git("add", ".")
  git("commit", "-qm", "base")
  write("shared.txt", { "first commit" })
  write("new file.txt", { "new content" })
  git("rm", "removed.txt")
  git("mv", "old name.txt", "new name.txt")
  git("add", ".")
  git("commit", "-qm", "first")
  local first = git("rev-parse", "HEAD")
  write("shared.txt", { "second commit", "another line" })
  git("add", ".")
  git("commit", "-qm", "second")
  local second = git("rev-parse", "HEAD")
  local branch = git("branch", "--show-current")
  git("checkout", "-qb", "side")
  write("side.txt", { "from merge" })
  git("add", ".")
  git("commit", "-qm", "side")
  git("checkout", "-q", branch)
  git("merge", "--no-ff", "-qm", "merge", "side")
  local merge = git("rev-parse", "HEAD")
  git("commit", "--allow-empty", "-qm", "empty")
  local empty = git("rev-parse", "HEAD")
  -- A dirty worktree must never leak into the historical view or be overwritten.
  write("shared.txt", { "local edits" })
  local status = git("status", "--porcelain")
  local head = git("rev-parse", "HEAD")
  local response = table.concat({
    vim.json.encode({ sha = first, commit = { message = "first\nbody" } }),
    vim.json.encode({ sha = second, commit = { message = "second" } }),
    vim.json.encode({ sha = merge, commit = { message = "merge" } }),
    vim.json.encode({ sha = empty, commit = { message = "empty" } }),
  }, "\n") .. "\n"
  local code, choice = 0, 1
  vim.system = function(args, opts, callback)
    if args[1] ~= "gh" then return system(args, opts, callback) end
    assert(vim.tbl_contains(args, "--paginate"))
    assert(vim.tbl_contains(args, "repos/{owner}/{repo}/pulls/42/commits"))
    callback({ code = code, stdout = response, stderr = "API failure" })
  end
  vim.ui.select = function(items, opts, callback)
    assert(#items == 4)
    assert(opts.format_item(items[1]):find("first", 1, true))
    callback(items[choice], choice)
  end
  require("github-pr-reviewer").setup({ show_floats = false })
  require("github-pr-reviewer")._viewed_files = { ["shared.txt"] = true }
  vim.g.pr_review_number = 42
  local original_tab = vim.api.nvim_get_current_tabpage()
  vim.cmd("PRReviewMode")
  assert(vim.wait(1000, commits.is_active))
  -- Keep native diff-hunk navigation; commit shortcuts are buffer-local.
  assert(vim.fn.maparg("]c", "n") == "")
  assert(vim.fn.maparg("[c", "n") == "")
  for _, key in ipairs({ "<localleader>cn", "<localleader>cp", "c", "q" }) do
    assert(vim.fn.maparg(key, "n", false, true).buffer == 1)
    for _, mapping in ipairs(vim.api.nvim_get_keymap("n")) do
      assert(mapping.lhs ~= key, "Commit shortcut leaked globally: " .. key)
    end
  end
  check_buffer("/before/new file.txt", { "" })
  check_buffer("/after/new file.txt", { "new content" })
  -- Walk all files, including a rename represented as addition + deletion.
  local seen = {}
  for _ = 1, 6 do
    local name = vim.api.nvim_buf_get_name(0)
    seen[name:match("/after/(.-)%?buffer=")] = true
    if name:find("/after/shared.txt", 1, true) then
      check_buffer("/before/shared.txt", { "base" })
      check_buffer("/after/shared.txt", { "first commit" })
    elseif name:find("/after/removed.txt", 1, true) then
      check_buffer("/before/removed.txt", { "remove me" })
      check_buffer("/after/removed.txt", { "" })
    end
    commits.file(1)
  end
  for _, path in ipairs({ "shared.txt", "removed.txt", "old name.txt", "new name.txt", "new file.txt" }) do
    assert(seen[path], "Missing changed file " .. path)
  end
  -- The configured sidebar key must hide/show, from both list and diff panes.
  local function toggle_sidebar()
    local mapping = vim.fn.maparg("<C-e>", "n", false, true)
    assert(mapping.desc == "Toggle commit file list")
    mapping.callback()
  end
  assert(#vim.api.nvim_tabpage_list_wins(0) == 3)
  toggle_sidebar()
  assert(#vim.api.nvim_tabpage_list_wins(0) == 2)
  commits.file(1)
  assert(#vim.api.nvim_tabpage_list_wins(0) == 2)
  toggle_sidebar()
  assert(#vim.api.nvim_tabpage_list_wins(0) == 3)
  assert(vim.api.nvim_buf_get_name(0):find("pr-commit://files/", 1, true))
  toggle_sidebar()
  assert(#vim.api.nvim_tabpage_list_wins(0) == 2)
  vim.cmd("PRNextCommit")
  assert(#vim.api.nvim_tabpage_list_wins(0) == 2)
  require("github-pr-reviewer").toggle_review_buffer()
  assert(#vim.api.nvim_tabpage_list_wins(0) == 3)
  require("github-pr-reviewer").toggle_review_buffer()
  assert(#vim.api.nvim_tabpage_list_wins(0) == 2)
  commits.focus_files()
  assert(#vim.api.nvim_tabpage_list_wins(0) == 3)
  commits.file(0)
  check_buffer("/before/shared.txt", { "first commit" })
  check_buffer("/after/shared.txt", { "second commit", "another line" })
  vim.cmd("PRNextCommit")
  check_buffer("/before/side.txt", { "" })
  check_buffer("/after/side.txt", { "from merge" })
  vim.cmd("PRNextCommit")
  check_buffer("pr-commit://files/" .. empty, {
    "Commit 4/4: " .. empty:sub(1, 8), "empty", "<localleader>cp / <localleader>cn: prev/next commit | c: choose",
    "q: full PR | <CR>: open file", "", "(No file changes against first parent)",
  })
  vim.cmd("PRNextCommit") -- boundary is a no-op
  vim.cmd("PRPrevCommit")
  vim.cmd("PRPrevCommit")
  check_buffer("/after/shared.txt", { "second commit", "another line" })
  local reviewer = require("github-pr-reviewer")
  local pending = vim.deepcopy(reviewer._local_pending_comments)
  reviewer._visual_selection = { start_line = 1, end_line = 1, text = "bad historical suggestion" }
  reviewer.add_review_comment_with_selection()
  reviewer.add_pending_comment_with_selection()
  reviewer.add_review_comment()
  reviewer.add_pending_comment()
  assert(vim.deep_equal(reviewer._local_pending_comments, pending))
  vim.cmd("PRReviewMode")
  assert(not commits.is_active())
  assert(vim.api.nvim_get_current_tabpage() == original_tab)
  assert(#vim.api.nvim_list_tabpages() == 1)
  assert(vim.deep_equal(reviewer._viewed_files, { ["shared.txt"] = true }))
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    assert(not vim.b[buf].pr_commit_view, "Leaked commit buffer")
  end
  choice = nil -- cancel picker
  commits.open()
  vim.wait(50)
  assert(not commits.is_active())
  code = 1
  commits.open()
  vim.wait(50)
  assert(not commits.is_active())
  code, choice = 0, 1
  response = '{"sha":"invalid","commit":{"message":"bad"}}'
  commits.open()
  vim.wait(50)
  assert(not commits.is_active())
  assert(table.concat(notifications, "\n"):find("Failed to list PR commits", 1, true))
  assert(table.concat(notifications, "\n"):find("Invalid commit SHA", 1, true))
  assert(git("status", "--porcelain") == status)
  assert(git("rev-parse", "HEAD") == head)
  assert(vim.deep_equal(vim.fn.readfile("shared.txt"), { "local edits" }))
end, debug.traceback)
commits.close()
vim.system, vim.ui.select, vim.notify = system, select, notify
vim.cmd.cd(original_cwd)
vim.fn.delete(root, "rf")
if not ok then
  io.stderr:write(err .. "\n")
  vim.cmd("cquit 1")
end
print("Commit review tests passed")
vim.cmd("qa!")
