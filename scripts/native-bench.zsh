# Runs under a separate MSYS2 Zsh. Only the interactive child's ZLE time is
# measured, not the parent zpty transport or the PowerShell driver.
emulate -R zsh
setopt extendedglob
zmodload zsh/zpty || exit 1
zpty bench /usr/bin/zsh -f -i || exit 2
trap 'zpty -d bench 2>/dev/null' EXIT
IFS= read -r -d '' widget <<'ZLE'
PROMPT='' RPROMPT=''
unsetopt beep auto_list auto_menu correct bang_hist
autoload -Uz compinit
compinit -C -d /config/carapace/bridge/zsh/.zcompdump_capture || exit 2
zmodload zsh/datetime
bindkey -e
function _bench_word {
  _main_complete "$@"
  _bench_count=$compstate[nmatches]
}
zle -C bench-word .complete-word _bench_word
function _bench {
  local -i _bench_count=-1
  local -F 6 begin=$EPOCHREALTIME
  zle bench-word
  local -i elapsed=$(( (EPOCHREALTIME - begin) * 1000000 ))
  print -r -- $'\036TIME\t'"$elapsed"$'\t'"$_bench_count"$'\t'"$BUFFER"$'\037'
  BUFFER=''
  CURSOR=0
}
zle -N _bench
bindkey '^T' _bench
print -r -- $'\036READY\037'
ZLE
() {
  zpty -w bench "source $1"
  local line
  while zpty -r bench line; do
    if [[ $line == *$'\036READY\037'* ]]; then
      print -r -- READY
      return
    fi
  done
  return 1
} =(print -r -- "$widget") || exit 3
while IFS= read -r request; do
  [[ $request == (base64|clang)' --'[a-z]## ]] || exit 4
  zpty -w -n bench "$request"$'\024' || exit 5
  while zpty -r bench line; do
    if [[ $line == *$'\036TIME\t'*$'\037'* ]]; then
      line=${line#*$'\036'}
      print -r -- "${line%%$'\037'*}"
      break
    fi
  done
done
