vim.opt.rtp:append(vim.fn.getcwd())
local ui = require('github-pr-reviewer.ui')
local commits = {
  { sha = string.rep('a', 40), commit = { message = 'same title\nbody' } },
  { sha = string.rep('b', 40), commit = { message = 'same title' } },
}
local calls, choice, index = 0
local function selected(item, i) calls = calls + 1; choice, index = item, i end
vim.notify = function() end
vim.ui.select = function() error("loop or previous error loading module 'fzf-lua'") end
vim.fn.inputlist = function(items)
  assert(items[2] == '1. aaaaaaaa same title')
  return 2
end
ui.select_commit(commits, 'native', selected)
assert(calls == 1 and choice == commits[2] and index == 2)
package.preload['fzf-lua'] = function() error('serverstart(): no space left on device') end
ui.select_commit(commits, 'fzf-lua', selected)
assert(calls == 2 and index == 2)
vim.fn.inputlist = function() return 0 end
ui.select_commit(commits, 'native', selected)
assert(calls == 3 and choice == nil)
-- Telescope must bypass the broken global select and preserve the sorted entry's index.
local accept, entry
package.loaded.telescope = {}
package.loaded['telescope.finders'] = { new_table = function(opts)
  entry = opts.entry_maker(opts.results[2]); return opts
end }
package.loaded['telescope.config'] = { values = { generic_sorter = function() return {} end } }
package.loaded['telescope.actions'] = {
  close = function() end, select_default = { replace = function(_, fn) accept = fn end },
}
package.loaded['telescope.actions.state'] = { get_selected_entry = function() return entry end }
package.loaded['telescope.pickers'] = { new = function(_, opts)
  assert(opts.prompt_title == 'Review a PR commit')
  assert(entry.display == 'bbbbbbbb same title')
  return { find = function() opts.attach_mappings(1); accept(); accept() end }
end }
ui.select_commit(commits, 'telescope', selected)
assert(calls == 4 and choice == commits[2] and index == 2)
print('commit picker tests passed')
