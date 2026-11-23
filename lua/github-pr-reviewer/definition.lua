local M = {}
local method = 'textDocument/definition'

-- LSP servers index real project files; historical scratch URIs have no workspace identity.
local function source_position(snapshot, source, cursor)
  local row, column = cursor[1], cursor[2]
  local original = snapshot[row] or ''
  local start = column + 1
  while start > 1 and original:sub(start - 1, start - 1):match('[%w_]') do start = start - 1 end
  local finish = column + 1
  while finish <= #original and original:sub(finish, finish):match('[%w_]') do finish = finish + 1 end
  local symbol = original:sub(start, finish - 1)
  local offset = 0
  for _, hunk in ipairs(vim.diff(table.concat(snapshot, '\n') .. '\n', table.concat(source, '\n') .. '\n',
    { result_type = 'indices' })) do
    local old_start, old_count, new_start, new_count = unpack(hunk)
    if old_count == 0 then
      if row > old_start then offset = offset + new_count end
    elseif row >= old_start + old_count then
      offset = offset + new_count - old_count
    elseif row >= old_start then
      -- Match the same expression when only its arguments or indentation changed.
      if symbol == '' then return end
      local prefix = original:sub(1, start - 1):gsub('^%s+', '')
      local match
      for line = new_start, new_start + new_count - 1 do
        local text, from = source[line], 1
        while text do
          local first, last = text:find(symbol, from, true)
          if not first then break end
          if not text:sub(first - 1, first - 1):match('[%w_]')
            and not text:sub(last + 1, last + 1):match('[%w_]')
            and text:sub(1, first - 1):gsub('^%s+', '') == prefix then
            if match then return end -- Ambiguous expressions must not resolve to an arbitrary line.
            match = { line, first - 1 + column - (start - 1) }
          end
          from = last + 1
        end
      end
      return match
    else
      break
    end
  end
  return { row + offset, column }
end

function M.go_to_definition()
  local snapshot_buf = vim.api.nvim_get_current_buf()
  local path = vim.b[snapshot_buf].pr_commit_path or vim.b[snapshot_buf].pr_commit_definition_path
  local root = vim.b[snapshot_buf].pr_commit_root
  if not path or not root then return end
  local filename = root .. '/' .. path
  local source_buf = vim.fn.bufnr(filename)
  if (source_buf < 1 or not vim.api.nvim_buf_is_loaded(source_buf)) and vim.fn.filereadable(filename) == 0 then
    vim.notify('This historical file is absent from the current workspace; no LSP definition is available', vim.log.levels.WARN)
    return
  end
  source_buf = vim.fn.bufadd(filename)
  vim.api.nvim_buf_call(source_buf, function()
    vim.fn.bufload(source_buf)
    if vim.bo[source_buf].filetype == '' then vim.cmd('filetype detect') end
  end)
  local source = vim.api.nvim_buf_get_lines(source_buf, 0, -1, false)
  local cursor = vim.api.nvim_win_get_cursor(0)
  local position = source_position(vim.api.nvim_buf_get_lines(snapshot_buf, 0, -1, false), source, cursor)
  if not position then
    vim.notify('This historical expression changed or was removed in the current workspace; no reliable definition position', vim.log.levels.WARN)
    return
  end
  if #vim.lsp.get_clients({ bufnr = source_buf, method = method }) == 0 then
    vim.notify('No LSP definition provider is attached to the working-tree file; open it normally or start its language server, then retry gd', vim.log.levels.WARN)
    return
  end
  local win = vim.api.nvim_get_current_win()
  vim.lsp.buf_request_all(source_buf, method, function(client)
    return { textDocument = { uri = vim.uri_from_bufnr(source_buf) }, position = {
      line = position[1] - 1,
      character = vim.str_utfindex(source[position[1]], client.offset_encoding, position[2], false),
    } }
  end, function(responses)
    if not vim.api.nvim_win_is_valid(win) or vim.api.nvim_win_get_buf(win) ~= snapshot_buf then return end
    local locations, items, errors = {}, {}, {}
    for id, response in pairs(responses) do
      local client = vim.lsp.get_client_by_id(id)
      if client and response.result then
        local found = vim.islist(response.result) and response.result or { response.result }
        for _, location in ipairs(found) do
          table.insert(locations, { location, client.offset_encoding })
        end
        vim.list_extend(items, vim.lsp.util.locations_to_items(found, client.offset_encoding))
      elseif response.err or response.error then
        table.insert(errors, (response.err or response.error).message)
      end
    end
    if #locations == 0 then
      vim.notify(#errors > 0 and table.concat(errors, '\n') or 'No definition found in the current workspace', vim.log.levels.INFO)
      return
    end
    vim.api.nvim_set_current_win(win)
    require('github-pr-reviewer')._prepare_definition_jump()
    if #locations == 1 then
      vim.lsp.util.show_document(locations[1][1], locations[1][2], { focus = true })
    else
      vim.fn.setqflist({}, ' ', { title = 'Definitions (current workspace)', items = items })
      vim.cmd('botright copen')
    end
  end)
end

return M
