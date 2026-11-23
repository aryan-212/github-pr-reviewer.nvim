-- nvim --headless -u NONE -i NONE -l tests/definition.lua
vim.opt.rtp:append(vim.fn.getcwd())
local root = vim.fn.tempname()
vim.fn.mkdir(root, 'p')
root = vim.uv.fs_realpath(root)
local source_file, target_file = root .. '/source.rs', root .. '/definition.rs'
local original = { 'fn run() {', '    let db = Db::open_in_memory("legacy-lineage").await?;', '}' }
vim.fn.writefile(original, source_file)
vim.fn.writefile({ 'pub fn open_in_memory() {}' }, target_file)
local source_buf = vim.fn.bufadd(source_file)
vim.fn.bufload(source_buf)
-- Unsaved source edits must be used for line mapping without being written or replaced.
vim.api.nvim_buf_set_lines(source_buf, 0, 0, false, { '// inserted in working tree', '' })
local snapshot = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_name(snapshot, 'pr-commit://test/source.rs')
vim.api.nvim_buf_set_lines(snapshot, 0, -1, false, original)
vim.bo[snapshot].modifiable = false
vim.b[snapshot].pr_commit_path, vim.b[snapshot].pr_commit_root = 'source.rs', root
local saved = { get_clients = vim.lsp.get_clients, request = vim.lsp.buf_request_all,
  get_client = vim.lsp.get_client_by_id, notify = vim.notify }
local warnings, requests = {}, {}
local client = { offset_encoding = 'utf-16', id = 123 }
local has_client = true
vim.notify = function(message) table.insert(warnings, message) end
vim.lsp.get_clients = function(opts)
  assert(opts.bufnr == source_buf and opts.method == 'textDocument/definition')
  return has_client and { client } or {}
end
vim.lsp.get_client_by_id = function(id) assert(id == 123); return client end
local result = { [123] = { result = { { uri = vim.uri_from_fname(target_file),
  range = { start = { line = 0, character = 7 }, ['end'] = { line = 0, character = 21 } } } } } }
local delayed
vim.lsp.buf_request_all = function(buf, method, params, callback)
  assert(buf == source_buf and method == 'textDocument/definition')
  table.insert(requests, params(client))
  if delayed == false then delayed = callback else callback(result) end
end
local function go(row, column)
  vim.api.nvim_set_current_buf(snapshot)
  vim.api.nvim_win_set_cursor(0, { row or 2, column or (original[2]:find('open_in_memory', 1, true) - 1) })
  require('github-pr-reviewer.definition').go_to_definition()
end
local ok, err = xpcall(function()
  go()
  assert(requests[1].textDocument.uri == vim.uri_from_bufnr(source_buf))
  assert(requests[1].position.line == 3)
  assert(requests[1].position.character == original[2]:find('open_in_memory', 1, true) - 1)
  assert(vim.api.nvim_buf_get_name(0) == target_file)
  assert(vim.deep_equal(vim.fn.readfile(source_file), original))
  assert(vim.bo[source_buf].modified)
  local jumps = vim.fn.getjumplist()[1]
  local found = false
  for _, jump in ipairs(jumps) do found = found or jump.bufnr == snapshot end
  assert(found, 'Definition jump must retain the snapshot in the jumplist')
  -- Changed arguments still refer to the same expression; map its symbol, not a stale column.
  vim.api.nvim_buf_set_lines(source_buf, 3, 4, false, { '        let db = Db::open_in_memory("updated-argument").await?;' })
  go()
  assert(#requests == 2)
  assert(requests[2].position.line == 3 and requests[2].position.character == 21)
  -- Ambiguous or deleted expressions must never jump to a guessed location.
  vim.api.nvim_buf_set_lines(source_buf, 3, 4, false, {
    '    let db = Db::open_in_memory("one").await?;',
    '    let db = Db::open_in_memory("two").await?;',
  })
  go()
  assert(#requests == 2 and vim.api.nvim_get_current_buf() == snapshot)
  assert(warnings[#warnings]:find('no reliable', 1, true))
  -- Unicode before the symbol must be converted to the server's UTF-16 columns.
  local unicode = '    /*😀*/ let db = Db::open_in_memory("legacy-lineage").await?;'
  vim.bo[snapshot].modifiable = true
  vim.api.nvim_buf_set_lines(snapshot, 1, 2, false, { unicode })
  vim.bo[snapshot].modifiable = false
  vim.api.nvim_buf_set_lines(source_buf, 0, -1, false, { 'fn run() {', unicode, '}' })
  vim.b[snapshot].pr_commit_definition_path = 'source.rs'
  vim.b[snapshot].pr_commit_path = nil
  local byte_column = unicode:find('open_in_memory', 1, true) - 1
  go(2, byte_column)
  assert(requests[3].position.character == byte_column - 2)
  -- An unrelated buffer entered while the server replies must remain selected.
  delayed = false
  go(2, byte_column)
  local other = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_set_current_buf(other)
  delayed(result)
  assert(vim.api.nvim_get_current_buf() == other)
  delayed = nil
  has_client = false
  local count = #requests
  go(2, byte_column)
  assert(#requests == count and warnings[#warnings]:find('No LSP definition provider', 1, true))
  vim.b[snapshot].pr_commit_path = 'removed.rs'
  go(2, byte_column)
  assert(#requests == count and warnings[#warnings]:find('absent', 1, true))
end, debug.traceback)
vim.lsp.get_clients, vim.lsp.buf_request_all = saved.get_clients, saved.request
vim.lsp.get_client_by_id, vim.notify = saved.get_client, saved.notify
vim.fn.delete(root, 'rf')
if not ok then io.stderr:write(err .. '\n'); vim.cmd('cquit 1') end
print('Commit definition lookup tests passed')
vim.cmd('qa!')
