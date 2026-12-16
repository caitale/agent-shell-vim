" probe_sticky.vim — 高亮组在 :colorscheme / clear / 切形态下的行为实测
"（builtin-colors design D3 的依据；两轮扫地僧评审的结论都在这里）
"
" 规则按「组的当前形态」分，不按 fresh / 粘性分：
"   • 粘性位：只要组曾被 `highlight default link` 建过就永久存在（v0.7.0 升级用户的全部组都有；
"     本 change 起不再用 default，新装用户没有）。带粘性位的组——
"       :colorscheme → 还原成那个 default link；highlight clear → 也还原成它；highlight X NONE → 无效
"   • direct（有色值）：直接 `highlight link` 无效，必须先 Reset
"   • 非 default link：:colorscheme → **cleared**（这是「theme 档也必须重做」的根据）
"
" 由此得出的实现约束：
"   ① 切档必须先 Reset = `highlight clear X` + `highlight X ctermfg=NONE guifg=NONE`（两步缺一不可）
"   ② OnColorScheme 对三档都重做（builtin 的 direct 被清、theme 的 link 被清、none 露头成有色）
"   ③ :colorscheme 之后重做时不必 Reset（此时组要么 cleared、要么 default link，link / direct 直接生效）
"
" 跑法（仓库根；要有真实颜色的主题才看得出差别）：
"   vim -u ~/.vimrc -n -es --not-a-term -S t/probe_sticky.vim -c 'qa!'
" 输出：/tmp/asv3/sticky.out
set nomore
let s:rows = []
function! P(s)
  call add(s:rows, a:s)
endfunction
function! Hl(g)
  return substitute(execute('silent! highlight ' . a:g), '\n', ' | ', 'g')
endfunction
" 沿 links to 追到链终点，再读 fg#（hlID 不沿链接链）。
" 注意：fg# 只在 termguicolors 开着时可读；-u ~/.vimrc 下它本来就是开的。
function! Fg(g)
  let l:cur = a:g
  for l:i in range(5)
    let l:t = execute('silent! highlight ' . l:cur)
    let l:m = matchlist(l:t, 'links to \(\w\+\)')
    if empty(l:m)
      break
    endif
    let l:cur = l:m[1]
  endfor
  if !hlexists(l:cur)
    return '(undefined)'
  endif
  return string(synIDattr(hlID(l:cur), 'fg#'))
endfunction
" 可靠的 reset：不管粘性位是什么形态，都把组打成 direct 无色
function! Reset(g)
  execute 'highlight clear ' . a:g
  execute 'highlight ' . a:g .. ' ctermfg=NONE guifg=NONE'
endfunction

call P('#META colors_name=' . (exists('g:colors_name') ? g:colors_name : '(none)'))
let s:g = 'StickyProbe'

" 模拟 v0.7.0 遗留：default link 建组（粘性位就位）
highlight default link StickyProbe String
call P('① v0.7.0 遗留:              ' . Hl(s:g) . '  fg=' . Fg(s:g))

" builtin 档：direct
highlight StickyProbe guifg=#123456 ctermfg=99
call P('② builtin(direct):          ' . Hl(s:g) . '  fg=' . Fg(s:g))
colorscheme default
call P('③ :colorscheme → 粘性露头:    ' . Hl(s:g) . '  fg=' . Fg(s:g))
highlight StickyProbe guifg=#123456 ctermfg=99
call P('④ builtin 重 apply:         ' . Hl(s:g) . '  fg=' . Fg(s:g))

" 不 clear 直接 link → 对 direct 组无效
highlight link StickyProbe Comment
call P('⑤ 不 clear 直接 link:        ' . Hl(s:g) . '  fg=' . Fg(s:g) .. '  ← 仍是 direct')

" builtin → theme：Reset 再 link
call Reset(s:g)
highlight link StickyProbe String
call P('⑥ Reset + link(切 theme):   ' . Hl(s:g) . '  fg=' . Fg(s:g))

" 粘性组切 theme 后 :colorscheme → 还原成 default link（String）。看似「跟随」其实是粘性位干的
colorscheme default
call P('⑦ 粘性组 + :colorscheme:      ' . Hl(s:g) . '  fg=' . Fg(s:g) .. '  ← 还原成 default link，不是 cleared')

" fresh 组用非 default link（tasks 1.3 去掉 default 后的真实形态）→ :colorscheme 后 cleared
highlight link StickyFresh String
call P('⑦a fresh 组非 default link:   ' . Hl('StickyFresh'))
colorscheme default
call P('⑦b fresh 组 + :colorscheme:    ' . Hl('StickyFresh') .. '  ← cleared！theme 档必须 OnColorScheme 重做')
highlight link StickyFresh String
call P('⑦c 重做 link 后:             ' . Hl('StickyFresh'))

" 单 clear 不够：粘性组 clear 后还原成 default link，不是 cleared
highlight clear StickyProbe
call P('⑧ 粘性组单 clear:            ' . Hl(s:g) . '  fg=' . Fg(s:g) .. '  ← 仍是 link')
highlight StickyProbe NONE
call P('⑨ highlight X NONE:          ' . Hl(s:g) .. '  ← 对粘性组无效')
highlight StickyProbe ctermfg=NONE guifg=NONE
call P('⑩ direct NONE 压回:          ' . Hl(s:g) . '  fg=' . Fg(s:g))

" 全流程循环：none → builtin → theme → none，每步 :colorscheme 一次
highlight StickyProbe guifg=#123456 ctermfg=99
call P('⑪ → builtin:                ' . Hl(s:g) . '  fg=' . Fg(s:g))
colorscheme default
call P('⑫ builtin + :colorscheme:      ' . Hl(s:g) . '  fg=' . Fg(s:g) .. '  ← 露头')
highlight StickyProbe guifg=#123456 ctermfg=99
call P('⑬ builtin 重做:              ' . Hl(s:g) . '  fg=' . Fg(s:g))
call Reset(s:g)
highlight link StickyProbe String
call P('⑭ → theme(Reset + link):    ' . Hl(s:g) . '  fg=' . Fg(s:g))
colorscheme peachpuff
call P('⑮ theme + :colorscheme:       ' . Hl(s:g) . '  fg=' . Fg(s:g) .. '  ← 还原成 default link（看似跟随）')
highlight link StickyProbe String
call P('⑯ theme 重做 link:           ' . Hl(s:g) . '  fg=' . Fg(s:g))
call Reset(s:g)
call P('⑰ → none(Reset):            ' . Hl(s:g) . '  fg=' . Fg(s:g))
colorscheme desert
call P('⑱ none + :colorscheme:        ' . Hl(s:g) . '  fg=' . Fg(s:g) .. '  ← 露头成有色')
call Reset(s:g)
call P('⑲ none 重做(Reset):          ' . Hl(s:g) . '  fg=' . Fg(s:g))

call writefile(s:rows, '/tmp/asv3/sticky.out')
qa!
