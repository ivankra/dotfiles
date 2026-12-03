" Ctrl+Shift+arrows: switch window
" Super+Ctrl+Shift+arrows: resize window
"
" Simplified version of smart-splits.nvim / vim-tmux-navigator implementing
" just the core feature.

if exists('g:splits_vim_loaded')
  finish
endif
let g:splits_vim_loaded = 1

let s:in_tmux = !empty($TMUX) && !empty($TMUX_PANE)
let s:pane = shellescape($TMUX_PANE)

" @pane-is-vim 1: tmux.conf sends these keys to vim. In a vim/nvim :terminal,
" the outer one owns it. A stale 1 (vim was killed) is simply taken over.
function! s:SetPaneIsVim(value) abort
  call system('tmux set-option -p -t ' . s:pane . ' @pane-is-vim ' . a:value)
endfunction

if s:in_tmux && empty($VIM_TERMINAL) && empty($NVIM)
  call s:SetPaneIsVim(1)
  augroup splits_tmux
    autocmd!
    autocmd VimLeavePre * call s:SetPaneIsVim(0)
    if exists('##VimSuspend')
      autocmd VimSuspend * call s:SetPaneIsVim(0)
      autocmd VimResume * call s:SetPaneIsVim(1)
    endif
  augroup END
endif

" wincmd direction: tmux's pane_at_* edge, select-pane flag
let s:tmux_dir = {'h': ['left', 'L'], 'j': ['bottom', 'D'], 'k': ['top', 'U'], 'l': ['right', 'R']}

function! s:Navigate(dir) abort
  let l:win = winnr()
  try
    execute 'wincmd' a:dir
  catch  " E11 in the command-line window
    return
  endtry
  if winnr() == l:win && s:in_tmux
    " At vim's edge: next tmux pane, unless at tmux's edge too
    let [l:edge, l:flag] = s:tmux_dir[a:dir]
    call system(printf('tmux if -F -t %s "#{pane_at_%s}" "" "select-pane -t %s -%s"', s:pane, l:edge, s:pane, l:flag))
  endif
endfunction

" Move the divider that way: right/bottom one if any, else left/top; at vim's edge, tmux's
function! s:Resize(dir) abort
  let l:vert = a:dir =~# '[hl]'
  let l:has_next = winnr(l:vert ? 'l' : 'j') != winnr()
  if !l:has_next && winnr(l:vert ? 'h' : 'k') == winnr()
    if s:in_tmux
      call system('tmux resize-pane -t ' . s:pane . ' -' . s:tmux_dir[a:dir][1] . ' 3')
    endif
    return
  endif
  let l:grow = (a:dir =~# '[lj]') == l:has_next
  execute (l:vert ? 'vertical ' : '') . 'resize ' . (l:grow ? '+' : '-') . '3'
endfunction

" Ctrl/Shift/Alt+arrows (\e[1;6D...) in tmux/screen, as vim does in xterm
if &term =~# '^\%(screen\|tmux\)'
  execute "set <xUp>=\e[1;*A"
  execute "set <xDown>=\e[1;*B"
  execute "set <xRight>=\e[1;*C"
  execute "set <xLeft>=\e[1;*D"
endif

" <Cmd> where available: every mode, including terminal.
" Super is <T-> in terminals, <D-> in gvim/MacVim.
let [s:modes, s:rhs] = has('patch-8.2.1978')
      \ ? [['n', 'x', 'i', 't'], '<Cmd>call <SID>%s(%s)<CR>']
      \ : [['n'], ':<C-U>call <SID>%s(%s)<CR>']
for [s:key, s:dir] in [['Left', 'h'], ['Down', 'j'], ['Up', 'k'], ['Right', 'l']]
  for [s:mods, s:func] in [['C-S', 'Navigate'], ['T-C-S', 'Resize'], ['D-C-S', 'Resize']]
    for s:mode in s:modes
      execute printf('%snoremap <silent> <%s-%s> ' . s:rhs, s:mode, s:mods, s:key, s:func, string(s:dir))
    endfor
  endfor
endfor
