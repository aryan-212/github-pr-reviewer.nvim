-- Run from the repository: nvim --headless -u NONE -i NONE -l tests/commits.lua
vim.opt.rtp:append(vim.fn.getcwd())
local root = vim.fn.tempname()
vim.fn.mkdir(root, "p")
root = vim.uv.fs_realpath(root)
local original_cwd = vim.fn.getcwd()
local original_cache_home = vim.env.XDG_CACHE_HOME
local test_cache_home = vim.fn.tempname()
vim.env.XDG_CACHE_HOME = test_cache_home
local original_data_home = vim.env.XDG_DATA_HOME
local test_data_home = vim.fn.tempname()
vim.env.XDG_DATA_HOME = test_data_home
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
local ok, err = xpcall(function()
  vim.cmd.cd(root)
  git("init", "-q")
  git("config", "user.email", "test@example.com")
  git("config", "user.name", "Test")
  write("shared.txt", { "base" })
  write("removed.txt", { "remove me" })
  write("old name.txt", { "renamed content" })
  local separate = {}
  for i = 1, 20 do separate[i] = "line " .. i end
  write("separate.txt", separate)
  git("add", ".")
  git("commit", "-qm", "base")
  write("shared.txt", { "first commit", "fn introduced_earlier() {}" })
  write("new file.txt", { "new content", "fn earlier_helper() {}" })
  table.remove(separate, 1)
  table.insert(separate, "added at end")
  write("separate.txt", separate)
  git("rm", "removed.txt")
  git("mv", "old name.txt", "new name.txt")
  git("add", ".")
  git("commit", "-qm", "first")
  local first = git("rev-parse", "HEAD")
  write("shared.txt", { "second commit", "fn introduced_earlier() {}", "another line" })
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
  git("commit", "--allow-empty", "-qm", "head outside paginated sample")
  local pr_head = git("rev-parse", "HEAD")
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
    if args[2] == "pr" then callback({ code = 0, stdout = pr_head .. "\n", stderr = "" }); return end
    assert(vim.tbl_contains(args, "--paginate"))
    assert(vim.tbl_contains(args, "repos/{owner}/{repo}/pulls/42/commits"))
    callback({ code = code, stdout = response, stderr = "API failure" })
  end
  vim.ui.select = function(items, opts, callback)
    assert(#items == 4)
    assert(opts.format_item(items[1]):find("first", 1, true))
    callback(items[choice], choice)
  end
  local reviewer = require("github-pr-reviewer")
  reviewer.setup({ show_floats = false, show_comments = false, review_buffer = { width = 35 } })
  reviewer._viewed_files = { ["shared.txt"] = true }
  reviewer._review_files = { { path = "shared.txt", status = "M", viewed = true,
    stats = { additions = 0, modifications = 1, deletions = 0 } } }
  vim.g.pr_review_number = 42
  vim.g.pr_review_merge_base = git("rev-parse", first .. "^1")
  git("update-ref", "refs/remotes/origin/main", first .. "^1")
  vim.g.pr_review_base_branch = "main"
  vim.fn.mkdir(root .. "/nested", "p")
  vim.cmd.cd(root .. "/nested")
  local original_files, original_viewed = reviewer._review_files, reviewer._viewed_files
  local original_buf = vim.api.nvim_get_current_buf()
  reviewer.open_review_buffer()
  local original_sidebar = reviewer._review_buffer
  local original_tab = vim.api.nvim_get_current_tabpage()
  vim.cmd("PRReviewMode")
  vim.wait(10000, commits.is_active)
  assert(commits.is_active(), table.concat(notifications, "\n"))
  assert(commits.current().root == root and commits.current().head == pr_head)
  assert(vim.api.nvim_get_current_tabpage() == original_tab, "Commit review should use the same tab")
  local function sidebar_text()
    return table.concat(vim.api.nvim_buf_get_lines(reviewer._review_buffer, 0, -1, false), "\n")
  end
  assert(sidebar_text():find("Filters:", 1, true))
  assert(sidebar_text():find("Sort:", 1, true))
  assert(sidebar_text():find("📁 ./", 1, true))
  assert(sidebar_text():find(first:sub(1, 8), 1, true))
  assert(not reviewer._viewed_files["shared.txt"], "Full PR progress must not leak into commit progress")
  local function sidebar_key(key)
    vim.api.nvim_set_current_win(reviewer._review_window)
    local mapping = vim.fn.maparg(key, "n", false, true)
    assert(mapping.callback, key)
    mapping.callback()
  end
  local function open_file(path)
    reviewer.open_review_buffer()
    for line, item in pairs(vim.b[reviewer._review_buffer].pr_file_map) do
      if type(item) == "table" and item.path == path and not item.is_directory then
        vim.api.nvim_set_current_win(reviewer._review_window)
        vim.api.nvim_win_set_cursor(0, { tonumber(line), 0 })
        _G._pr_reviewer_open_file()
        assert(vim.wait(1000, function() return not reviewer._opening_file end))
        assert(vim.b.pr_commit_path == path)
        return vim.api.nvim_get_current_buf()
      end
    end
    error("File missing from shared sidebar: " .. path)
  end
  local function snapshot(path, expected)
    local buf = open_file(path)
    assert(vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), expected), path)
    assert(not vim.bo[buf].modifiable)
    assert(vim.wait(1000, function() return reviewer._buffer_hunks[buf] ~= nil end), path)
    return buf
  end
  snapshot("new file.txt", { "new content", "fn earlier_helper() {}" })
  snapshot("new name.txt", { "renamed content" })
  snapshot("old name.txt", { "" })
  snapshot("removed.txt", { "" })
  local buf = snapshot("shared.txt", { "first commit", "fn introduced_earlier() {}" })
  assert(vim.bo[buf].buftype == "" and vim.bo[buf].readonly)
  assert(vim.api.nvim_buf_get_name(buf):find(commits.current().head, 1, true))
  assert(vim.b[buf].pr_commit_root == root)
  assert(reviewer._review_files_ordered[1].stats)
  assert(vim.wait(1000, function() return reviewer._buffer_stats[buf].modifications == 1 end))
  for _, file in ipairs(reviewer._review_files) do
    if file.path == "separate.txt" then
      assert(vim.wait(1000, function() return file.stats.additions == 1 and file.stats.deletions == 1 end))
      assert(file.stats.modifications == 0)
    end
  end
  assert(open_file("shared.txt") == buf, "Repeated opens must reuse the snapshot buffer")
  vim.o.columns, vim.o.lines = 180, 60
  reviewer.toggle_floats()
  assert(vim.wait(1000, function() return reviewer._float_win_general
    and vim.api.nvim_win_is_valid(reviewer._float_win_general) end))
  local float_text = table.concat(vim.api.nvim_buf_get_lines(
    vim.api.nvim_win_get_buf(reviewer._float_win_general), 0, -1, false), "\n")
  assert(float_text:find(first:sub(1, 8), 1, true))
  reviewer.toggle_floats()
  local ns = vim.api.nvim_create_namespace("pr_review_diff")
  assert(vim.wait(1000, function() return #vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, {}) > 0 end))
  -- Shared directory collapse, viewed actions and filters.
  vim.api.nvim_set_current_win(reviewer._review_window)
  for line, item in pairs(vim.b[reviewer._review_buffer].pr_file_map) do
    if type(item) == "table" and item.is_directory then
      vim.api.nvim_win_set_cursor(0, { tonumber(line), 0 })
      _G._pr_reviewer_open_file()
      assert(#reviewer._review_files_ordered == 0)
      _G._pr_reviewer_open_file()
      break
    end
  end
  open_file("shared.txt")
  vim.api.nvim_set_current_win(reviewer._review_window)
  sidebar_key("m")
  assert(reviewer._viewed_files["shared.txt"])
  sidebar_key("fv")
  assert(#reviewer._review_files_ordered == 1)
  sidebar_key("fn")
  assert(#reviewer._review_files_ordered == 5)
  sidebar_key("fa")
  assert(#reviewer._review_files_ordered == 6)
  open_file("shared.txt")
  reviewer.toggle_diff_view()
  vim.lsp.util.show_document({ uri = vim.uri_from_fname(commits.current().checkout .. "/side.txt"),
    range = { start = { line = 0, character = 0 }, ["end"] = { line = 0, character = 1 } } }, "utf-16", { focus = true })
  assert(vim.wait(1000, function() return reviewer._diff_view_mode == "unified" end))
  assert(vim.api.nvim_buf_get_name(0) == commits.current().checkout .. "/side.txt")
  assert(vim.bo.readonly and not vim.bo.modifiable)
  open_file("shared.txt")
  reviewer.prev_file()
  assert(vim.b.pr_commit_path == "separate.txt")
  reviewer.next_file()
  assert(vim.b.pr_commit_path == "shared.txt")
  reviewer.toggle_diff_view()
  assert(reviewer._diff_view_mode == "split")
  reviewer.prev_file()
  assert(vim.wait(1000, function() return not reviewer._opening_file end))
  assert(vim.b.pr_commit_path == "separate.txt")
  assert(reviewer._diff_view_mode == "split")
  reviewer.next_file()
  assert(vim.wait(1000, function() return not reviewer._opening_file end))
  assert(vim.b.pr_commit_path == "shared.txt")
  local native_ns = vim.api.nvim_create_namespace("fixture_lsp_marks")
  local current = vim.api.nvim_get_current_buf()
  local native_mark = vim.api.nvim_buf_set_extmark(current, native_ns, 0, 0, { virt_text = {{"LSP", "Comment"}} })
  reviewer.fix_vsplit()
  assert(vim.wait(1000, function() return reviewer._diff_view_mode == "split" end))
  assert(#vim.api.nvim_buf_get_extmark_by_id(current, native_ns, native_mark, {}) == 2,
    "Split rebuilding must preserve LSP-owned namespaces")
  local split = reviewer._split_view_state
  assert(vim.bo[split.base_buf].buftype == "nofile" and not vim.bo[split.base_buf].modifiable)
  assert(vim.deep_equal(vim.api.nvim_buf_get_lines(split.base_buf, 0, -1, false), { "base" }))
  assert(vim.deep_equal(vim.api.nvim_buf_get_lines(split.current_buf, 0, -1, false), { "first commit", "fn introduced_earlier() {}" }))
  -- Same Ctrl-E implementation as full mode, including navigation while hidden.
  reviewer.toggle_review_buffer()
  assert(reviewer._review_window == nil)
  vim.cmd("PRNextCommit")
  assert(reviewer._review_window == nil)
  assert(reviewer._diff_view_mode == "split")
  split = reviewer._split_view_state
  local prior_ns = vim.api.nvim_create_namespace("pr_review_context")
  assert(vim.wait(2000, function()
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(split.current_buf, prior_ns, 0, -1, {})) do
      if mark[2] == 1 then return true end
    end
    return false
  end), "Earlier additions must remain highlighted beside native selected-commit diffs")
  assert(vim.deep_equal(vim.api.nvim_buf_get_lines(split.base_buf, 0, -1, false), { "first commit", "fn introduced_earlier() {}" }))
  assert(vim.deep_equal(vim.api.nvim_buf_get_lines(split.current_buf, 0, -1, false), { "second commit", "fn introduced_earlier() {}", "another line" }))
  reviewer.toggle_review_buffer()
  assert(vim.api.nvim_win_is_valid(reviewer._review_window))
  reviewer.toggle_diff_view()
  assert(reviewer._diff_view_mode == "unified")
  local second_buf = snapshot("shared.txt", { "second commit", "fn introduced_earlier() {}", "another line" })
  assert(#reviewer._review_files == 1)
  local context_ns = vim.api.nvim_create_namespace("pr_review_context")
  assert(vim.wait(2000, function()
    local marks = vim.api.nvim_buf_get_extmarks(second_buf, context_ns, 0, -1, { details = true })
    for _, mark in ipairs(marks) do
      if mark[2] == 1 and mark[4].line_hl_group == "PRReviewContextAdd" then return true end
    end
    return false
  end), "Earlier PR additions must be highlighted inside the same selected file")
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(second_buf, context_ns, 0, -1, {})) do
    assert(mark[2] ~= 0 and mark[2] ~= 2, "PR context must not duplicate selected-commit highlights")
  end
  -- Native gd can stay in the same buffer; context is already present at the destination.
  vim.lsp.util.show_document({ uri = vim.uri_from_bufnr(second_buf),
    range = { start = { line = 1, character = 3 }, ["end"] = { line = 1, character = 21 } } }, "utf-16", {focus=true})
  assert(commits.current().sha == second and vim.api.nvim_win_get_cursor(0)[1] == 2)
  -- A previous commit's separate added file receives full-PR decorations without changing selection.
  vim.lsp.util.show_document({ uri = vim.uri_from_fname(commits.current().checkout .. "/new file.txt"),
    range = { start = { line = 1, character = 3 }, ["end"] = { line = 1, character = 17 } } }, "utf-16", {focus=true})
  local context_buf = vim.api.nvim_get_current_buf()
  assert(vim.b[context_buf].pr_commit_context and reviewer._buffer_jumped[context_buf])
  local navigation_settled = false
  vim.defer_fn(function() navigation_settled = true end, 100)
  assert(vim.wait(1000, function() return navigation_settled end))
  assert(vim.api.nvim_win_get_cursor(0)[1] == 2, "PR context highlighting must preserve the native gd destination")
  assert(vim.wait(2000, function() return #vim.api.nvim_buf_get_extmarks(context_buf, ns, 0, -1, {}) > 0 end))
  assert(commits.current().sha == second and #reviewer._review_files == 1)
  assert(vim.bo.readonly and not vim.bo.modifiable)
  reviewer.toggle_diff_view()
  assert(vim.api.nvim_buf_get_lines(reviewer._split_view_state.base_buf, 0, -1, false)[1] == "")
  reviewer.toggle_diff_view()
  open_file("shared.txt")
  assert(not vim.b.pr_commit_context)
  vim.cmd("PRNextCommit")
  snapshot("side.txt", { "from merge" })
  assert(#reviewer._review_files == 1)
  reviewer.toggle_diff_view()
  vim.api.nvim_set_current_win(reviewer._split_view_state.left_win)
  vim.fn.maparg("<localleader>cn", "n", false, true).callback()
  assert(#reviewer._review_files == 0)
  assert(sidebar_text():find("No file changes", 1, true))
  assert(vim.api.nvim_buf_get_lines(0, 0, -1, false)[1] == "")
  vim.cmd("PRNextCommit")
  assert(commits.current().sha == empty)
  vim.cmd("PRPrevCommit")
  assert(reviewer._diff_view_mode == "split", "Empty commits must preserve the selected diff view")
  reviewer.toggle_diff_view()
  vim.cmd("PRPrevCommit")
  vim.cmd("PRPrevCommit")
  assert(reviewer._viewed_files["shared.txt"], "Commit progress must survive commit switches")
  snapshot("shared.txt", { "first commit", "fn introduced_earlier() {}" })
  local pending = vim.deepcopy(reviewer._local_pending_comments)
  reviewer._visual_selection = { start_line = 1, end_line = 1, text = "bad historical suggestion" }
  reviewer.add_review_comment_with_selection()
  reviewer.add_pending_comment_with_selection()
  reviewer.add_review_comment()
  reviewer.add_pending_comment()
  assert(vim.deep_equal(reviewer._local_pending_comments, pending))
  vim.cmd("PRReviewMode")
  assert(not commits.is_active())
  assert(reviewer._review_files == original_files)
  assert(reviewer._viewed_files == original_viewed)
  assert(reviewer._review_buffer == original_sidebar)
  assert(vim.api.nvim_get_current_buf() == original_buf)
  assert(vim.api.nvim_win_is_valid(reviewer._review_window))
  assert(#vim.api.nvim_list_tabpages() == 1)
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.b[b].pr_commit_view then
      assert(vim.b[b].pr_commit_workspace and vim.bo[b].readonly and not vim.bo[b].modifiable)
    end
  end
  -- Full mode still compares the worktree, and its split/sidebar survive a round trip.
  vim.cmd("edit " .. vim.fn.fnameescape(root .. "/shared.txt"))
  assert(vim.api.nvim_buf_get_lines(0, 0, -1, false)[1] == "local edits")
  reviewer.toggle_diff_view()
  assert(reviewer._diff_view_mode == "split")
  vim.cmd("PRReviewMode")
  vim.wait(10000, commits.is_active)
  assert(commits.is_active(), table.concat(notifications, "\n"))
  assert(reviewer._diff_view_mode == "split")
  local commit_split = reviewer._split_view_state
  assert(vim.api.nvim_buf_get_lines(commit_split.current_buf, 0, -1, false)[1] == "new content")
  commits.close()
  assert(reviewer._diff_view_mode == "split")
  assert(vim.api.nvim_buf_get_lines(reviewer._split_view_state.current_buf, 0, -1, false)[1] == "local edits")
  reviewer.toggle_diff_view()
  -- Switching modes also closes sidebars, so exercise both transitions with only the sidebar left.
  vim.api.nvim_set_current_win(reviewer._review_window)
  vim.cmd("only")
  commits.open()
  vim.wait(10000, commits.is_active)
  assert(commits.is_active(), table.concat(notifications, "\n"))
  assert(vim.b.pr_commit_path == "new file.txt")
  vim.api.nvim_set_current_win(reviewer._review_window)
  vim.cmd("only")
  commits.close()
  assert(not commits.is_active())
  assert(reviewer._review_files == original_files)
  assert(vim.api.nvim_buf_get_lines(0, 0, -1, false)[1] == "local edits")
  assert(vim.api.nvim_win_is_valid(reviewer._review_window))
  -- Full-mode file collection must also return root-relative tracked and untracked paths.
  write("local.txt", { "untracked in subdirectory" })
  reviewer._review_files = {}
  reviewer.open_review_buffer()
  assert(vim.wait(2000, function() return #reviewer._review_files > 0 end))
  local found_shared, found_untracked = false, false
  for _, file in ipairs(reviewer._review_files) do
    found_shared = found_shared or file.path == "shared.txt"
    found_untracked = found_untracked or file.path == "nested/local.txt"
  end
  assert(found_shared and found_untracked)
  vim.fn.delete("local.txt")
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
  assert(vim.deep_equal(vim.fn.readfile(root .. "/shared.txt"), { "local edits" }))
end, debug.traceback)
commits.close()
vim.system, vim.ui.select, vim.notify = system, select, notify
vim.cmd.cd(original_cwd)
vim.fn.delete(root, "rf")
vim.fn.delete(test_data_home, "rf")
vim.fn.delete(test_cache_home, "rf")
vim.env.XDG_CACHE_HOME = original_cache_home
vim.env.XDG_DATA_HOME = original_data_home
if not ok then
  io.stderr:write(err .. "\n")
  vim.cmd("cquit 1")
end
print("Commit review tests passed")
vim.cmd("qa!")
