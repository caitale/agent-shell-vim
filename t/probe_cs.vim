" design 前置实证：colorscheme 对插件 highlight 组的影响
" 跑法：vim -u ~/.vimrc -n -es --not-a-term -S t/probe_cs.vim -c 'qa!'   （带用户主题）
"       vim -Nu NONE -n -es -S t/probe_cs.vim -c 'qa!'                   （无主题）
let s:rows = []
function! P(s)
  call add(s:rows, a:s)
endfunction
function! Chain(g)
  return substitute(execute('silent highlight ' . a:g), '\n', ' | ', 'g')
endfunction

call P('#META colors_name=' . (exists('g:colors_name') ? g:colors_name : '(none)') . ' bg=' . &background)

" ① 插件建好高亮组（当前代码：highlight default link）
AgentOpen right
call P('① after plugin Open:')
call P('   ' . Chain('AgentShellAI'))
call P('   ' . Chain('AgentShellPERM'))

" ② 模拟「切 colorscheme」：重新执行一次 colorscheme，看插件的组还在不在
let s:cs = exists('g:colors_name') ? g:colors_name : 'default'
execute 'colorscheme ' . s:cs
call P('② after :colorscheme ' . s:cs . ' again:')
call P('   ' . Chain('AgentShellAI'))
call P('   ' . Chain('AgentShellPERM'))

" ③ 用户自定义组（非 default、直接给色值）在 colorscheme 后还在吗
highlight AgentShellTest guifg=#ff0000 ctermfg=9
execute 'colorscheme ' . s:cs
call P('③ custom group after :colorscheme: ' . Chain('AgentShellTest'))

" ④ 通用组（String 等）被主题重定义后，插件链接组是否自动跟随
call P('④ String now: ' . Chain('String'))

" ⑤ 重新 Open：插件会重建吗
AgentOpen right
call P('⑤ after plugin Open again:')
call P('   ' . Chain('AgentShellAI'))

" ⑥ 不带 default 的 highlight link 能覆盖主题里已有的同名组吗
highlight link AgentShellAI Comment
call P('⑥ forced link to Comment: ' . Chain('AgentShellAI'))

" ⑦ ColorScheme 自动命令的触发时机（有没有在 colorscheme 之后被调到）
augroup ASProbe
  autocmd!
  autocmd ColorScheme * call add(s:rows, '⑦ ColorScheme autocmd fired; colors_name=' . (exists('g:colors_name') ? g:colors_name : '(none)'))
augroup END
execute 'colorscheme ' . s:cs
call P('⑧ after registering autocmd + :colorscheme: see ⑦ above/below')

call writefile(s:rows, '/tmp/asv3/cs.out')
qa!
