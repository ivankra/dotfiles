" Interprets filenames of the form <filename>:<line>[:<col>] as the instruction
" to open <filename> (if it exists) and position the cursor at a given line number.
"
" Also strips prefix in git diff paths: a/file, b/file, and with
" diff.mnemonicPrefix c/ (commit), i/ (index), w/ (worktree), o/ (object),
" 1/ 2/ (--no-index). The rest of the path is looked up in the current
" directory, then in the git root (git diff paths are relative to it). gf/gF
" on such a path does the same, via 'includeexpr'.

if has("autocmd")

augroup FileLineJump
  autocmd!
  autocmd BufNewFile *:*,[abciow12]/* nested call s:gotoline()
augroup END

" Git diff path prefixes, default and diff.mnemonicPrefix.
let s:git_prefix = '^[abciow12]/'

" Top directory of the git repo containing the current directory, or "".
" .git is a directory, or a file in worktrees and submodules.
function! s:GitRoot()
  let l:git = finddir('.git', getcwd() . ';')
  if empty(l:git)
    let l:git = findfile('.git', getcwd() . ';')
  endif
  if empty(l:git)
    return ""
  endif
  return fnamemodify(substitute(fnamemodify(l:git, ':p'), '/$', '', ''), ':h')
endfunction

" path with its git diff prefix stripped, found in the current directory or
" the git root; "" if not a prefixed path or not found.
function! s:FindGitPath(path)
  if a:path !~# s:git_prefix
    return ""
  endif
  let l:rest = substitute(a:path, s:git_prefix, '', '')
  if filereadable(l:rest)
    return l:rest
  endif
  let l:root = s:GitRoot()
  if !empty(l:root) && filereadable(l:root . '/' . l:rest)
    " Not :~, filereadable() doesn't expand ~
    return fnamemodify(l:root . '/' . l:rest, ':.')
  endif
  return ""
endfunction

" 'includeexpr' for gf: used only when v:fname itself isn't found.
function! s:IncludeExpr()
  let l:found = s:FindGitPath(v:fname)
  return empty(l:found) ? v:fname : l:found
endfunction
let &includeexpr = expand('<SID>') . 'IncludeExpr()'

" Wipe the <filename>:<line> buffer after the BufNewFile event is over. Wiping
" it right away breaks the BufNewFile handlers that run after this one for the
" same buffer (guess-indent.nvim: "Invalid buffer id").
function! s:WipeLater(bufn)
  call timer_start(0, function('s:Wipe', [a:bufn]))
endfunction

function! s:Wipe(bufn, timer)
  if bufexists(a:bufn) && empty(win_findbuf(a:bufn)) && !getbufvar(a:bufn, '&modified')
    exec "silent! bwipeout " . a:bufn
  endif
endfunction

function! s:gotoline()
  " A name matching both patterns (w/file:10) fires this twice. The first
  " call has already switched to the real file: skip the second.
  if bufnr("%") != str2nr(expand("<abuf>"))
    return
  endif

  " filename[:row[:col]][:]
  let l:matches = matchlist(bufname("%"), '^\(.\{-}\)\%(:\(\d\+\)\%(:\(\d\+\)\)\?\)\?:\?$')
  if empty(l:matches)
    return
  endif
  let [l:file, l:row, l:col] = l:matches[1:3]

  " Git diff path: if there is no a/ (b/, i/, ...) directory, strip the prefix
  if l:file =~# s:git_prefix && !isdirectory(matchstr(l:file, '^.'))
    let l:file = s:FindGitPath(l:file)
  elseif l:file ==# bufname("%")
    " Plain new file: no :row, no prefix to strip
    return
  endif
  if empty(l:file) || !filereadable(l:file)
    return
  endif

  let l:bufn = bufnr("%")
  " Set while opening: restore-cursor autocmds (nvim/plugin/autocmds.lua)
  " skip the file, the cursor goes to the given line instead
  let g:fileline_jump = !empty(l:row)
  try
    exec "edit " . fnameescape(l:file)
  finally
    unlet! g:fileline_jump
  endtry
  if !empty(l:col)
    call cursor(l:row, l:col)
  elseif !empty(l:row)
    exec ":" . l:row
  endif
  call s:WipeLater(l:bufn)
  if !empty(l:row) && foldlevel(l:row) > 0
    exec ":foldopen!"
  endif
endfunction

endif  " has("autocmd")
