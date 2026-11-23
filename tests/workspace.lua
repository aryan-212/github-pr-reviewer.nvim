-- nvim --headless -u NONE -i NONE -l tests/workspace.lua
local plugin = vim.fn.getcwd()
vim.opt.rtp:append(plugin)
vim.cmd('filetype on')
local root, cache = vim.fn.tempname(), vim.fn.tempname()
vim.fn.mkdir(root, 'p')
root = vim.uv.fs_realpath(root)
local previous_cache = vim.env.XDG_CACHE_HOME
vim.env.XDG_CACHE_HOME = cache
local workspace = require('github-pr-reviewer.workspace')
local clients = {}
local old_notify = vim.notify
vim.notify = function() end
local function git(...)
  local args = { 'git', '-C', root }
  vim.list_extend(args, { ... })
  local result = vim.system(args, {text=true}):wait()
  assert(result.code == 0, result.stderr)
  return vim.trim(result.stdout)
end
local ok, err = xpcall(function()
  git('init', '-q')
  git('config', 'user.name', 'LSP Test')
  git('config', 'user.email', 'test@example.com')
  vim.fn.writefile({'local version = "historical"', 'return helper()'}, root .. '/source.lua')
  vim.fn.writefile({'function helper() end'}, root .. '/target.lua')
  git('add', '.')
  git('commit', '-qm', 'historical')
  local sha = git('rev-parse', 'HEAD')
  vim.fn.writefile({'local version = "PR head"', 'return helper()'}, root .. '/source.lua')
  vim.fn.writefile({'function helper() end', '-- Full PR context'}, root .. '/target.lua')
  git('add', '.')
  git('commit', '-qm', 'PR head')
  local head_sha = git('rev-parse', 'HEAD')
  vim.fn.writefile({'local version = "working tree"', 'return 2'}, root .. '/source.lua')
  local status, head = git('status', '--porcelain'), git('rev-parse', 'HEAD')
  vim.lsp.config('pr_fixture', { cmd = { 'python3', plugin .. '/tests/fixture_lsp.py' },
    filetypes = {'lua'}, root_markers = {'.git'} })
  vim.lsp.enable('pr_fixture')
  local buf = workspace.open(root, head_sha, 'source.lua', sha)
  vim.api.nvim_set_current_buf(buf)
  assert(vim.bo[buf].buftype == '' and vim.bo[buf].filetype == 'lua')
  assert(vim.bo[buf].readonly and not vim.bo[buf].modifiable)
  assert(vim.api.nvim_buf_get_name(buf):sub(1, #root) ~= root)
  assert(vim.api.nvim_buf_get_lines(buf,0,1,false)[1] == 'local version = "historical"')
  assert(vim.wait(5000, function() return #vim.lsp.get_clients({bufnr=buf}) > 0 end))
  local client = vim.lsp.get_clients({bufnr=buf})[1]
  clients[#clients+1] = client
  local checkout = vim.b[buf].pr_commit_workspace
  assert(client.config.root_dir == checkout, vim.inspect(client.config))
  assert(workspace.source_root(checkout) == root)
  assert(workspace.source_root(checkout .. "/subdir") == root)
  assert(vim.fn.readfile(checkout .. '/source.lua')[1] == 'local version = "PR head"')
  assert(vim.fn.readfile(checkout .. '/target.lua')[2] == '-- Full PR context')
  local params = {textDocument={uri=vim.uri_from_bufnr(buf)},position={line=1,character=8}}
  for _, method in ipairs({'definition','typeDefinition','implementation','references','hover','documentSymbol','signatureHelp'}) do
    params.context = {includeDeclaration=true}
    local response = client:request_sync('textDocument/' .. method, params, 3000, buf)
    assert(response and not response.err and response.result, method)
    if method == 'definition' or method == 'references' then
      for _, location in ipairs(response.result) do
        assert(vim.uri_to_fname(location.uri):sub(1,#checkout+1) == checkout .. '/')
      end
    end
  end
  assert(vim.wait(3000, function() return #vim.diagnostic.get(buf) > 0 end))
  assert(vim.diagnostic.get(buf)[1].message == 'local version = "historical"')
  -- Native definition navigation opens the historical target and protects it automatically.
  vim.lsp.buf.definition()
  assert(vim.wait(3000, function() return vim.api.nvim_buf_get_name(0) == checkout .. '/target.lua' end))
  assert(vim.bo.readonly and not vim.bo.modifiable)
  assert(not pcall(vim.cmd, 'write!'))
  local target_uri = vim.uri_from_fname(checkout .. '/target.lua')
  local edit = {{range={start={line=0,character=0},['end']={line=0,character=0}},newText='EDIT'}}
  vim.lsp.util.apply_text_edits(edit, vim.api.nvim_get_current_buf(), 'utf-16')
  assert(vim.api.nvim_buf_get_lines(0,0,1,false)[1] == 'function helper() end')
  local ordinary = vim.fn.bufadd(root .. '/source.lua')
  vim.fn.bufload(ordinary)
  local ordinary_before = vim.api.nvim_buf_get_lines(ordinary,0,-1,false)
  local mixed = {changes={[target_uri]=edit,[vim.uri_from_bufnr(ordinary)]=edit}}
  vim.lsp.util.apply_workspace_edit(mixed, 'utf-16')
  assert(vim.deep_equal(vim.api.nvim_buf_get_lines(ordinary,0,-1,false),ordinary_before))
  local rejected = vim.lsp.handlers['workspace/applyEdit'](nil,{edit=mixed},{client_id=client.id})
  assert(rejected.applied == false)
  for _, operation in ipairs({{kind='delete',uri=target_uri},
    {kind='rename',oldUri=target_uri,newUri=vim.uri_from_fname(checkout .. '/renamed.lua')},
    {kind='create',uri=vim.uri_from_fname(checkout .. '/created.lua')}}) do
    vim.lsp.util.apply_workspace_edit({documentChanges={operation}}, 'utf-16')
  end
  assert(vim.fn.filereadable(checkout .. '/target.lua') == 1)
  assert(vim.fn.filereadable(checkout .. '/renamed.lua') == 0)
  assert(vim.fn.filereadable(checkout .. '/created.lua') == 0)
  -- Ordinary project files keep normal LSP editing behavior.
  vim.lsp.util.apply_text_edits(edit, ordinary, 'utf-16')
  assert(vim.api.nvim_buf_get_lines(ordinary,0,1,false)[1]:sub(1,4) == 'EDIT')
  -- Commit changes are in-memory read views of one stable project and one LSP client.
  workspace.clear_views(checkout)
  local next_buf = workspace.open(root, head_sha, 'source.lua', head_sha)
  assert(next_buf == buf and vim.lsp.get_clients({bufnr=buf})[1].id == client.id)
  assert(vim.api.nvim_buf_get_lines(buf,0,1,false)[1] == 'local version = "PR head"')
  assert(vim.wait(3000,function() return vim.diagnostic.get(buf)[1]
    and vim.diagnostic.get(buf)[1].message == 'local version = "PR head"' end))
  workspace.clear_views(checkout)
  assert(workspace.open(root, head_sha, 'source.lua', sha) == buf)
  assert(vim.lsp.get_clients({bufnr=buf})[1].id == client.id)
  assert(vim.wait(3000,function() return vim.diagnostic.get(buf)[1]
    and vim.diagnostic.get(buf)[1].message == 'local version = "historical"' end))
  local _, count = git('worktree','list','--porcelain'):gsub('worktree ', '')
  assert(count == 2, 'Expected the original checkout plus just one shared PR workspace')
  assert(workspace.ensure(root,head_sha) == checkout)
  assert(not pcall(workspace.open,root,head_sha,'../source.lua',sha))
  assert(vim.uv.fs_symlink(root .. '/source.lua',checkout .. '/escape.lua'))
  assert(not pcall(workspace.open,root,head_sha,'escape.lua',sha))
  vim.uv.fs_unlink(checkout .. '/escape.lua')
  assert(git('status','--porcelain') == status and git('rev-parse','HEAD') == head)
end, debug.traceback)
for _, client in ipairs(clients) do client:stop(true) end
vim.lsp.enable('pr_fixture', false)
vim.notify = old_notify
vim.fn.delete(cache, 'rf')
vim.fn.delete(root, 'rf')
vim.env.XDG_CACHE_HOME = previous_cache
if not ok then io.stderr:write(err .. '\n'); vim.cmd('cquit 1') end
print('Native commit-workspace LSP and read-only protection tests passed')
vim.cmd('qa!')
