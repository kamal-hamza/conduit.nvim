" coc.nvim source for conduit's prompt buffers (`@` mentions, `/` commands).
" The work is in lua/conduit/completion/coc.lua.

function! coc#source#conduit#init() abort
  return v:lua.require('conduit.completion.coc').init()
endfunction

function! coc#source#conduit#get_startcol(opt) abort
  return v:lua.require('conduit.completion.coc').startcol(a:opt)
endfunction

function! coc#source#conduit#complete(opt, cb) abort
  call a:cb(v:lua.require('conduit.completion.coc').complete(a:opt))
endfunction

function! coc#source#conduit#on_complete(item) abort
  call v:lua.require('conduit.completion.coc').on_complete(a:item)
endfunction
