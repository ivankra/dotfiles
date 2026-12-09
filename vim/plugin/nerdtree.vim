" NERDTree file explorer config

if exists("g:nerdtree_vim_loaded") || !has("autocmd")
  finish
endif
let g:nerdtree_vim_loaded = 1

" Show dotfiles (toggle with I), as nvim-tree's filters
let g:NERDTreeShowHidden = 1
" No "Press ? for help" header
let g:NERDTreeMinimalUI = 1
" Folder arrows (default: ▸ ▾)
let g:NERDTreeDirArrowExpandable = "▶"
let g:NERDTreeDirArrowCollapsible = "▼"
" Keep netrw for `vim dir/` and :e dir/, as oil.nvim does in nvim
let g:NERDTreeHijackNetrw = 0

" Toggle the tree, revealing the current file when opening, like nvim-tree's
" NvimTreeFindFileToggle. Called at keypress: packages load after plugin/.
" In netrw (`vim dir/`), reveal the directory it shows.
function! s:FindFileToggle() abort
  if !exists("g:loaded_nerd_tree")
    echoerr "NERDTree is not installed"
    return
  endif
  if g:NERDTree.IsOpen()
    NERDTreeClose
  elseif &filetype ==# "netrw" && isdirectory(get(b:, "netrw_curdir", ""))
    " Trailing /: NERDTreeFind takes the :h of a non-file, i.e. the parent
    " without it. Its <args> go in '...', so double any '.
    execute "NERDTreeFind" substitute(substitute(b:netrw_curdir, "/*$", "/", ""), "'", "''", "g")
  elseif &buftype ==# "" && filereadable(expand("%:p"))
    NERDTreeFind
  else
    NERDTree
  endif
endfunction

nnoremap <silent> <C-B> :<C-U>call <SID>FindFileToggle()<CR>
nnoremap <silent> <leader>e :<C-U>call <SID>FindFileToggle()<CR>

augroup NERDTreeVim
  autocmd!
  " :q in the last editor window also closes the tree, instead of leaving
  " it alone in the tab (as nvim-tree.lua's QuitPre autocmd)
  autocmd QuitPre * if winnr("$") == 2 && exists("g:NERDTree") && g:NERDTree.IsOpen()
        \ && g:NERDTree.GetWinNum() != winnr() | NERDTreeClose | endif
augroup END
