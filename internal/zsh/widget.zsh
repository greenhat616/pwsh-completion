# Source only the private compinit dump and an optional explicitly selected plugin.
unset PWSH_ZLE_INIT
PROMPT='' RPROMPT=''
unsetopt beep auto_list auto_menu correct bang_hist
bindkey -e
bindkey '^U' kill-whole-line
bindkey '^M' undefined-key
bindkey '^J' undefined-key
bindkey '^I' complete-word
autoload -Uz compinit
compinit -C -d /config/carapace/bridge/zsh/.zcompdump_capture || exit 2
source /config/carapace/bridge/zsh/.zshrc || exit 3
zstyle ':completion:*' insert-tab false
zstyle ':completion:*' list-grouped false
zstyle ':completion:*' list-separator ''
zmodload zsh/zutil
function _host_end { print -r -- $'\036END\037' }
function _host_widget {
  zle complete-word
  BUFFER=''
  CURSOR=0
  _host_end
}
zle -N _host_widget
bindkey '^I' _host_widget
function compadd {
  setopt localoptions extendedglob norcexpandparam
  local -a _got _tips
  local _i _v _d _ref
  local -A _p _s _hp _hs
  local -i _dir=0
  for (( _i=1; _i <= $#; _i++ )); do
    case "$argv[_i]" in
      --|-) break ;;
      -[AOD]|-[a-z]#[AOD]) builtin compadd "$@"; return $? ;;
      -d)
        (( ++_i ))
        _ref=$argv[_i]
        if [[ $_ref == [a-zA-Z_][a-zA-Z0-9_]# ]]; then
          _tips=( "${(@P)_ref}" )
        fi ;;
      -f) _dir=1 ;;
    esac
  done
  builtin compadd -A _got -D _tips "$@"
  (( $#_got )) || return 1
  zparseopts -E P:=_p S:=_s p:=_hp s:=_hs
  for (( _i=1; _i <= $#_got; _i++ )); do
    _v=$IPREFIX$_p$_hp$_got[_i]$_hs$_s
    [[ -n $_v && $_v != *[[:cntrl:]]* ]] || continue
    if (( _dir )) && [[ -d $_v && $_v != */ ]]; then _v+=/; fi
    _d=${_tips[_i]#"${_got[_i]}"}
    _d=${_d##[[:space:]]#}
    print -r -- $'\036ITEM\t'"$_v"$'\t'"${_d//[[:cntrl:]]/ }"$'\037'
  done
  return 0
}
print -r -- $'\036READY\037'
