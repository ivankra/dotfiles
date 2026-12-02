" vim-airline statusline and tabline. Vim only: nvim uses lualine.
if exists("g:airline_vim_loaded") || !has("autocmd")
  finish
endif
let g:airline_vim_loaded = 1

" Theme from the colorscheme; dracula-dark uses dracula's
let g:airline_theme_map = {"dracula": "dracula"}

" Hide encoding when utf-8[unix]
let g:airline#parts#ffenc#skip_expected_string = "utf-8[unix]"

" No trailing/mixed-indent warnings
let g:airline#extensions#whitespace#enabled = 0

" Hex code of the char under cursor, before filetype. A function part:
" a raw '0x%02B' part loses its separator.
function! AirlineHex() abort
  return printf("0x%02X", char2nr(matchstr(getline("."), '\%' . col(".") . 'c.')))
endfunction

" Top/Bot/N% line:col
let g:airline_section_z = "%P %l:%c"

" Buffers as tabs, like nvim's bufferline: hidden with one buffer, file
" names only unless two match
let g:airline#extensions#tabline#enabled = 1
let g:airline#extensions#tabline#buffer_min_count = 2
let g:airline#extensions#tabline#formatter = "unique_tail_improved"
let g:airline#extensions#tabline#fnamemod = ":t"

" Shift+PgUp/PgDown: previous/next buffer in tabline order, as in nvim
function! s:CycleBuffer(dir) abort
  if exists("g:loaded_airline") && get(g:, "airline#extensions#tabline#enabled", 0)
    let buffers = airline#extensions#tabline#buflist#list()
    let i = index(buffers, bufnr("%"))
    if i > -1
      execute "buffer" buffers[(i + a:dir + len(buffers)) % len(buffers)]
      return
    endif
  endif
  execute (a:dir > 0 ? "bnext" : "bprevious")
endfunction
if has("patch-8.2.1978")
  nnoremap <S-PageUp> <Cmd>call <SID>CycleBuffer(-1)<CR>
  nnoremap <S-PageDown> <Cmd>call <SID>CycleBuffer(1)<CR>
  inoremap <S-PageUp> <Cmd>call <SID>CycleBuffer(-1)<CR>
  inoremap <S-PageDown> <Cmd>call <SID>CycleBuffer(1)<CR>
else
  nnoremap <silent> <S-PageUp> :<C-U>call <SID>CycleBuffer(-1)<CR>
  nnoremap <silent> <S-PageDown> :<C-U>call <SID>CycleBuffer(1)<CR>
  inoremap <silent> <S-PageUp> <C-O>:call <SID>CycleBuffer(-1)<CR>
  inoremap <silent> <S-PageDown> <C-O>:call <SID>CycleBuffer(1)<CR>
endif

augroup AirlineVim
  autocmd!
  " Airline shows the mode. On VimEnter: packages load after plugin/
  autocmd VimEnter * ++once if exists("g:loaded_airline") | set noshowmode | endif
  autocmd User AirlineAfterInit call airline#parts#define_function("hex", "AirlineHex")
        \ | let g:airline_section_x = airline#section#create_right(["hex", "filetype"])
augroup END
