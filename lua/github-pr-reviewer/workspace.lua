local M = {}
local workspaces = {}
local installed = false

local function git(root, args)
  local command = { 'git', '-C', root }
  vim.list_extend(command, args)
  local result = vim.system(command, { text = true }):wait()
  if result.code ~= 0 then error(vim.trim(result.stderr or 'Git command failed')) end
  return vim.trim(result.stdout)
end

local function workspace_for(filename)
  filename = vim.fs.normalize(filename)
  for root, workspace in pairs(workspaces) do
    if filename:sub(1, #root + 1) == root .. '/' then return workspace end
  end
end

local function protected_uri(uri)
  if not uri then return false end
  local ok, filename = pcall(vim.uri_to_fname, uri)
  return ok and workspace_for(filename) ~= nil
end

local function set_view(buf, content)
  if not vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), content) then
    local readonly = vim.bo[buf].readonly
    vim.bo[buf].readonly = false
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, content)
    vim.bo[buf].readonly = readonly
  end
  vim.bo[buf].modified = false
  vim.bo[buf].modifiable = false
end

local function readonly_message()
  vim.notify('Historical commit workspaces are read-only; edit the full PR working tree instead', vim.log.levels.WARN)
end

local function protected_edit(edit)
  for uri in pairs(edit.changes or {}) do if protected_uri(uri) then return true end end
  for _, change in ipairs(edit.documentChanges or {}) do
    if protected_uri(change.uri) or protected_uri(change.oldUri) or protected_uri(change.newUri)
      or (change.textDocument and protected_uri(change.textDocument.uri)) then return true end
  end
  return false
end

function M.source_root(directory)
  local normalized = vim.fs.normalize(directory)
  local workspace = workspaces[normalized] or workspace_for(normalized)
  return workspace and workspace.source
end

function M.protect_buffer(buf)
  local name = vim.api.nvim_buf_get_name(buf)
  local workspace = workspace_for(name)
  if not workspace then return false end
  vim.b[buf].pr_commit_view = true
  local relative = name:sub(#workspace.path + 2)
  vim.b[buf].pr_commit_path = relative
  local view = workspace.views[relative]
  vim.b[buf].pr_commit_sha = view and view.sha or workspace.sha
  if view and vim.api.nvim_buf_is_loaded(buf) then set_view(buf, view.lines) end
  vim.b[buf].pr_commit_root = workspace.source
  vim.b[buf].pr_commit_workspace = workspace.path
  vim.bo[buf].readonly = true
  vim.bo[buf].modifiable = false
  vim.bo[buf].swapfile = false
  if not vim.b[buf].pr_commit_write_guard then
    vim.b[buf].pr_commit_write_guard = true
    vim.api.nvim_create_autocmd('BufWriteCmd', { buffer = buf, callback = function()
      error('Historical commit workspaces are read-only')
    end })
  end
  return true
end

function M.setup()
  if installed then return end
  installed = true
  vim.api.nvim_create_autocmd({ 'BufReadPost', 'BufEnter', 'LspAttach' }, {
    group = vim.api.nvim_create_augroup('PRCommitWorkspaces', { clear = true }),
    callback = function(args) M.protect_buffer(args.buf) end,
  })
  -- Refuse a mixed workspace edit atomically, including edits to unopened files and file operations.
  local apply_workspace_edit = vim.lsp.util.apply_workspace_edit
  vim.lsp.util.apply_workspace_edit = function(edit, encoding)
    if protected_edit(edit) then readonly_message(); return end
    return apply_workspace_edit(edit, encoding)
  end
  local apply_text_edits = vim.lsp.util.apply_text_edits
  vim.lsp.util.apply_text_edits = function(edits, buf, encoding)
    if workspace_for(vim.api.nvim_buf_get_name(buf)) then readonly_message(); return end
    return apply_text_edits(edits, buf, encoding)
  end
  local apply_edit = vim.lsp.handlers['workspace/applyEdit']
  vim.lsp.handlers['workspace/applyEdit'] = function(err, params, ctx, config)
    if params and params.edit and protected_edit(params.edit) then
      return { applied = false, failureReason = 'Historical commit workspaces are read-only' }
    end
    return apply_edit(err, params, ctx, config)
  end
end

function M.ensure(source, sha)
  M.setup()
  assert(sha:match('^%x+$') and #sha == 40, 'Invalid commit SHA')
  local cache = vim.fn.stdpath('cache') .. '/github-pr-reviewer/commits/' .. vim.fn.sha256(source):sub(1, 16)
  local path = cache .. '/' .. sha
  if not vim.uv.fs_stat(path) then
    vim.fn.mkdir(cache, 'p')
    vim.notify('Preparing LSP workspace for commit ' .. sha:sub(1, 8), vim.log.levels.INFO)
    git(source, { '-c', 'core.hooksPath=/dev/null', 'worktree', 'add', '--detach', path, sha })
  end
  path = vim.uv.fs_realpath(path)
  assert(git(path, { 'rev-parse', '--show-toplevel' }) == path, 'Invalid cached commit workspace')
  assert(git(path, { 'rev-parse', 'HEAD' }) == sha, 'Cached workspace has a different commit')
  assert(git(path, { 'status', '--porcelain', '--untracked-files=no' }) == '',
    'Cached commit workspace has modified source files; preserve those changes before reusing it: ' .. path)
  workspaces[path] = workspaces[path] or { path = path, sha = sha, source = source, views = {} }
  return path
end

function M.clear_views(root)
  local workspace = workspaces[root]
  if not workspace then return end
  local previous = workspace.views
  workspace.views = {}
  for relative in pairs(previous) do
    local name = root .. '/' .. relative
    local buf = vim.fn.bufnr(name)
    if buf > 0 and vim.api.nvim_buf_is_loaded(buf) then
      local content = vim.fn.filereadable(name) == 1 and vim.fn.readfile(name) or {}
      set_view(buf, content)
      for _, name in ipairs({ 'pr_review_diff', 'pr_review_changes', 'pr_review_context', 'pr_review_hunk_hints' }) do
        local ns = vim.api.nvim_get_namespaces()[name]
        if ns then vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1) end
      end
      vim.b[buf].pr_commit_context = nil
      M.protect_buffer(buf)
    end
  end
end

function M.open(source, head, relative, selected)
  local root = M.ensure(source, head)
  local normalized = vim.fs.normalize(relative)
  assert(normalized ~= '..' and normalized:sub(1, 3) ~= '../' and normalized:sub(1, 1) ~= '/', 'Invalid review path')
  local filename = root .. '/' .. relative
  local existing = filename
  while not vim.uv.fs_lstat(existing) do existing = vim.fs.dirname(existing) end
  local resolved = vim.uv.fs_realpath(existing)
  assert(resolved and (resolved == root or resolved:sub(1, #root + 1) == root .. '/'),
    'Review path resolves outside the isolated PR workspace')
  local stat = vim.uv.fs_lstat(filename)
  assert(not stat or stat.type ~= 'link', 'Symbolic-link changes must be inspected as a diff preview')
  local result = vim.system({ 'git', '-C', source, 'show', selected .. ':' .. relative }, { text = true }):wait()
  if result.code ~= 0 then error(vim.trim(result.stderr or 'Cannot load historical file')) end
  local text = result.stdout:gsub('\n$', '')
  local content = text == '' and {} or vim.split(text, '\n', { plain = true })
  workspaces[root].views[relative] = { sha = selected, lines = content }
  local buf = vim.fn.bufadd(filename)
  if not vim.api.nvim_buf_is_loaded(buf) then
    vim.api.nvim_buf_call(buf, function() vim.fn.bufload(buf) end)
  end
  M.protect_buffer(buf)
  vim.api.nvim_buf_call(buf, function()
    if vim.bo[buf].filetype == '' then vim.cmd('filetype detect') end
  end)
  return buf
end

return M
