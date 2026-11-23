-- nvim --headless -u NONE -i NONE -l tests/review_window.lua
vim.opt.rtp:append(vim.fn.getcwd())
vim.o.hidden = true
local reviewer = require('github-pr-reviewer')
reviewer.setup({ show_comments = false, show_floats = false })
local ok, err = xpcall(function()
  local file = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(file, 0, -1, false, { 'unsaved local edits' })
  vim.wo.number = true
  vim.wo.wrap = true
  vim.g.pr_review_number = 42
  reviewer._review_files = { { path = 'fixture.txt', status = 'M', viewed = false,
    stats = { additions = 0, modifications = 0, deletions = 0 } } }
  reviewer.open_review_buffer()
  reviewer.toggle_review_buffer()
  assert(reviewer._review_window == nil)
  assert(vim.api.nvim_get_current_buf() == file)
  reviewer.open_review_buffer()
  local tab = vim.api.nvim_get_current_tabpage()
  vim.api.nvim_set_current_win(reviewer._review_window)
  vim.cmd('only')
  -- Floating windows must not count as a second ordinary window.
  local float_buf = vim.api.nvim_create_buf(false, true)
  local float = vim.api.nvim_open_win(float_buf, false,
    { relative = 'editor', row = 0, col = 0, width = 10, height = 1, focusable = false })
  reviewer.toggle_review_buffer()
  assert(reviewer._review_window == nil)
  assert(vim.api.nvim_get_current_tabpage() == tab)
  assert(vim.api.nvim_get_current_buf() ~= reviewer._review_buffer)
  assert(vim.bo.modifiable and vim.wo.number and vim.wo.wrap)
  assert(not vim.wo.winfixwidth and not vim.wo.winfixheight)
  assert(vim.deep_equal(vim.api.nvim_buf_get_lines(file, 0, -1, false), { 'unsaved local edits' }))
  vim.api.nvim_win_close(float, true)
  reviewer.open_review_buffer()
  vim.api.nvim_set_current_win(reviewer._review_window)
  vim.cmd('only')
  -- q must use the same safe close path as Ctrl-E.
  vim.fn.maparg('q', 'n', false, true).callback()
  assert(reviewer._review_window == nil)
  reviewer.open_review_buffer()
  -- A stale sidebar handle must not close a window now displaying a user buffer.
  local stale = reviewer._review_window
  vim.api.nvim_win_set_buf(stale, file)
  reviewer.toggle_review_buffer()
  assert(reviewer._review_window == nil and vim.api.nvim_win_is_valid(stale))
  assert(vim.api.nvim_win_get_buf(stale) == file)
  -- The sidebar-only tab must remain open even when another tab exists.
  vim.api.nvim_set_current_win(stale)
  vim.cmd('only')
  vim.cmd('tabnew')
  local other_tab = vim.api.nvim_get_current_tabpage()
  vim.api.nvim_set_current_tabpage(tab)
  reviewer.open_review_buffer()
  vim.api.nvim_set_current_win(reviewer._review_window)
  vim.cmd('only')
  reviewer.toggle_review_buffer()
  assert(vim.api.nvim_get_current_tabpage() == tab)
  assert(vim.api.nvim_tabpage_is_valid(other_tab))
  assert(#vim.api.nvim_list_tabpages() == 2)
  -- If the alternate buffer was deleted, hiding the sidebar must create an editable replacement.
  reviewer.open_review_buffer()
  local sidebar_win = reviewer._review_window
  vim.api.nvim_set_current_win(sidebar_win)
  vim.cmd('only')
  local alternate = vim.fn.bufnr('#')
  if alternate > 0 and alternate ~= reviewer._review_buffer and vim.api.nvim_buf_is_valid(alternate) then
    vim.api.nvim_buf_delete(alternate, { force = true })
  end
  reviewer.toggle_review_buffer()
  assert(reviewer._review_window == nil)
  assert(vim.api.nvim_win_is_valid(sidebar_win) and vim.bo.modifiable)
  assert(vim.api.nvim_get_current_buf() ~= reviewer._review_buffer)
  vim.g.pr_review_number = nil
end, debug.traceback)
if not ok then io.stderr:write(err .. '\n'); vim.cmd('cquit 1') end
print('Review sidebar last-window tests passed')
vim.cmd('qa!')
