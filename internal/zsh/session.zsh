# A single interactive child provides the real ZLE completion context.
emulate -R zsh
zmodload zsh/zpty || exit 1
zpty worker /usr/bin/zsh -f -i || exit 2
trap 'zpty -d worker 2>/dev/null' EXIT
() {
  zpty -w worker "source $1"
  local line
  while zpty -r worker line; do
    if [[ $line == *$'\036READY\037'* ]]; then
      print -r -- READY
      return 0
    fi
  done
  return 1
} =(print -r -- "$PWSH_ZLE_INIT") || exit 3

while IFS= read -r request; do
  if [[ $request == DIR$'\t'* ]]; then
    request=${request#*$'\t'}
    request=$'\e[200~'"${request%%$'\t'*}"$'\e[201~\024'"${request#*$'\t'}"
  fi
  # No accept-line keystroke. Ctrl-U discards the last completion.
  zpty -w -n worker $'\025'"$request"$'\t' || exit 4
  while zpty -r worker line; do
    if [[ $line == *$'\036BADDIR\037'* ]]; then
      print -r -- BADDIR
      break
    fi
    if [[ $line == *$'\036END\t'*$'\037'* ]]; then
      line=${line#*$'\036'}
      print -r -- "${line%%$'\037'*}"
      break
    fi
    if [[ $line == *$'\036ITEM\t'*$'\037'* ]]; then
      line=${line#*$'\036'}
      print -r -- "${line%%$'\037'*}"
    fi
  done
done
