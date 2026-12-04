#!/usr/bin/env bash
# ВНИМАНИЕ! Данный порт утилиты RegAcc сделан на скорую руку!
# Используйте на свой страх и риск!
# Портировано без помощи мозга!
#
# RegAcc - EXBO TOKEN VIEWER, порт RegAcc.bat на Linux (Wine/Proton).
# Правит user.reg в Wine-префиксе напрямую, сам Wine не вызывает.
# Лаунчер и wineserver должны быть закрыты при сохранении и переключении.
#
# Префикс: переменная EXBO_PREFIX, либо автоопределение Steam/Proton,
# либо скрипт спросит путь к папке с user.reg и запомнит его.

set -u

LOCAL_VERSION=1
APPID=1818450
CONF_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/regacc"
CONF_FILE="$CONF_DIR/prefix"
DB_FILE="$CONF_DIR/accounts.tsv"

printf '\033]0;EXBO TOKEN VIEWER\007'

mkdir -p "$CONF_DIR" && chmod 700 "$CONF_DIR"
touch "$DB_FILE" && chmod 600 "$DB_FILE"

# ---------- поиск префикса ----------

find_prefix() {
  local c
  for c in \
    "$HOME/.steam/steam/steamapps/compatdata/$APPID/pfx" \
    "$HOME/.local/share/Steam/steamapps/compatdata/$APPID/pfx" \
    "$HOME/.var/app/com.valvesoftware.Steam/.local/share/Steam/steamapps/compatdata/$APPID/pfx"
  do
    if [[ -f $c/user.reg ]]; then echo "$c"; return 0; fi
  done
  return 1
}

strip_quotes() {
  local s="$1"
  s="${s#\"}"
  s="${s%\"}"
  s="${s#\'}"
  s="${s%\'}"
  printf '%s' "$s"
}

PREFIX="${EXBO_PREFIX:-}"
if [[ -z $PREFIX && -f $CONF_FILE ]]; then PREFIX="$(<"$CONF_FILE")"; fi
if [[ -z $PREFIX || ! -f $PREFIX/user.reg ]]; then PREFIX="$(find_prefix || true)"; fi
if [[ -z $PREFIX ]]; then
  echo "Wine prefix not found automatically."
  read -r -p "Path to the prefix (folder that contains user.reg): " PREFIX
  PREFIX="$(strip_quotes "$PREFIX")"
  PREFIX="${PREFIX/#\~/$HOME}"
fi
PREFIX="$(strip_quotes "$PREFIX")"
PREFIX="${PREFIX/#\~/$HOME}"
if [[ ! -f $PREFIX/user.reg ]]; then
  echo "user.reg not found in: $PREFIX"
  exit 1
fi
printf '%s\n' "$PREFIX" > "$CONF_FILE"
chmod 600 "$CONF_FILE"
REG="$PREFIX/user.reg"

# ---------- работа с user.reg ----------

unesc() {
  printf '%s\n' "$1" | sed -e 's/\\\\/\\/g' -e 's/\\"/"/g' -e 's/\\n/\n/g' -e 's/\\r/\r/g' -e 's/\\t/\t/g'
}

# get_reg NAME -> сырое значение из секции [Software\\EXBO] (регистр имён не важен)
get_reg() {
  awk -v want="$1" '
    function is_exbo_sec(line,    s) {
      s = tolower(line)
      sub(/^[[:space:]]*\[/, "", s)
      sub(/\].*$/, "", s)
      return (s == "software\\\\exbo")
    }
    /^[[:space:]]*\[/ {
      insec = is_exbo_sec($0)
      next
    }
    insec && /^[[:space:]]*"/ {
      eq = index($0, "=")
      if (eq < 4) next
      name = substr($0, 2, eq - 3)
      if (tolower(name) == tolower(want)) {
        val = substr($0, eq + 1)
        sub(/^[[:space:]]+/, "", val)
        sub(/^str\([0-9]+\):/, "", val)
        sub(/^"/, "", val)
        sub(/"[[:space:]]*$/, "", val)
        print val
        exit
      }
    }
  ' "$REG"
}

# set_reg LOGIN SESSION -> обновляет EXBO_LOGIN, EXBO_SESSION, EXBO_AUTO_AUTH в [Software\\EXBO]
set_reg() {
  local tmp rc bak
  tmp="$(mktemp "$REG.XXXXXX")" || return 1
  bak="$REG.regacc.bak"
  LOGIN="$1" SESS="$2" awk '
    function is_exbo_sec(line,    s) {
      s = tolower(line)
      sub(/^[[:space:]]*\[/, "", s)
      sub(/\].*$/, "", s)
      return (s == "software\\\\exbo")
    }
    function emit() {
      print "\"EXBO_LOGIN\"=str(2):\"" ENVIRON["LOGIN"] "\""
      print "\"EXBO_SESSION\"=str(2):\"" ENVIRON["SESS"] "\""
      print "\"EXBO_AUTO_AUTH\"=str(2):\"true\""
      emitted = 1
      done = 1
    }
    /^[[:space:]]*\[/ {
      if (insec && !emitted) emit()
      insec = is_exbo_sec($0)
      print
      next
    }
    insec {
      if ($0 ~ /^[[:space:]]*"EXBO_(LOGIN|SESSION|AUTO_AUTH)"=/) next
    }
    { print }
    END {
      if (insec && !emitted) emit()
      if (!done) exit 3
    }
  ' "$REG" > "$tmp"
  rc=$?
  if (( rc != 0 )); then
    rm -f "$tmp"
    return "$rc"
  fi
  if [[ ! -f $bak ]]; then
    cp -p "$REG" "$bak" || true
  fi
  chmod --reference="$REG" "$tmp" 2>/dev/null || true
  mv -f "$tmp" "$REG"
}

# Атомарное обновление файла базы accounts.tsv
commit_db() {
  local tmp="$1"
  chmod 600 "$tmp" || return 1
  mv -f "$tmp" "$DB_FILE"
}

# ---------- вспомогательное ----------

pause() { read -r -n1 -s -p "Press any key to continue . . ." _; echo; }

require_closed() {
  if pgrep -x wineserver >/dev/null 2>&1; then
    echo "wineserver is running: close the launcher/game first,"
    echo "otherwise user.reg is stale and your changes may be overwritten."
    local a
    read -r -p "Continue anyway? (y/N): " a
    [[ $a == [yY] ]] || return 1
  fi
  return 0
}

choose_account() {
  local title=$1 mode=$2 prompt=$3 i l s n
  while true; do
    i=0
    clear
    echo ":: $title"
    echo
    if [[ ! -s $DB_FILE ]]; then
      echo "No saved accounts available."
      pause
      return 1
    fi
    while IFS=$'\t' read -r l s n; do
      i=$((i + 1))
      case $mode in
        delete) echo "  $i. $(unesc "$l")" ;;
        edit)   echo "  $i. $(unesc "$l") (Current note: $n)" ;;
        *)      echo "  $i. $(unesc "$l") (Note: $n)" ;;
      esac
    done < "$DB_FILE"
    echo "  0. Back"
    echo
    read -r -p "$prompt" CHOICE
    if [[ -z $CHOICE || $CHOICE == 0 ]]; then return 1; fi
    if [[ $CHOICE =~ ^[0-9]+$ ]] && (( CHOICE >= 1 && CHOICE <= i )); then return 0; fi
    echo "Invalid choice."
    pause
  done
}

# ---------- действия ----------

get_current_exbo() {
  local l
  l="$(get_reg EXBO_LOGIN)"
  if [[ -n $l ]]; then
    echo "      Login: $(unesc "$l")"
  else
    echo "      Login not found (Launcher session is empty)"
  fi
}

save_token() {
  clear
  echo ":: Saving current EXBO session..."
  require_closed || { pause; return; }
  local login sess note tmp
  login="$(get_reg EXBO_LOGIN)"
  sess="$(get_reg EXBO_SESSION)"
  if [[ -z $login ]]; then
    echo "Error: Active EXBO session not found."
    pause
    return
  fi
  echo "Detected login: $(unesc "$login")"
  read -r -p "Enter a note for this account (or press Enter): " note
  note="${note//$'\t'/ }"
  [[ -z $note ]] && note="Empty"

  tmp="$(mktemp "$CONF_DIR/.db.XXXXXX")" || { echo "Database write error."; pause; return; }
  if L="$login" S="$sess" N="$note" awk -F'\t' -v OFS='\t' '
       BEGIN { l = ENVIRON["L"] ""; s = ENVIRON["S"]; n = ENVIRON["N"] }
       $1 "" == l { print l, s, n; found = 1; next }
       { print }
       END { if (!found) print l, s, n }
     ' "$DB_FILE" > "$tmp" && commit_db "$tmp"
  then
    echo "Token for $(unesc "$login") saved successfully."
  else
    rm -f "$tmp"
    echo "Database write error."
  fi
  pause
}

list_tokens() {
  local i=1 l s n
  clear
  echo ":: Saved accounts list:"
  echo "----------------------------------------------------"
  if [[ ! -s $DB_FILE ]]; then
    echo "Database is empty."
  else
    while IFS=$'\t' read -r l s n; do
      echo "[$i] Name: $(unesc "$l") | Note: $n"
      i=$((i + 1))
    done < "$DB_FILE"
  fi
  echo "----------------------------------------------------"
  pause
}

switch_token() {
  choose_account "Select account to switch (Insert token):" switch "Enter account number: " || return
  require_closed || { pause; return; }
  local line l s
  line="$(sed -n "${CHOICE}p" "$DB_FILE")"
  IFS=$'\t' read -r l s _ <<< "$line"
  if set_reg "$l" "$s"; then
    echo "Token successfully injected! EXBO_AUTO_AUTH set to true."
    echo "Active account: $(unesc "$l")"
  else
    echo "Failed: EXBO key not found in user.reg."
    echo "Start the launcher once and log in so Wine creates the key, then retry."
  fi
  pause
}

delete_token() {
  choose_account "Select account to DELETE:" delete "Enter number to delete: " || return
  local tmp
  tmp="$(mktemp "$CONF_DIR/.db.XXXXXX")" || { echo "Database write error."; pause; return; }
  if IDX="$CHOICE" awk 'NR != ENVIRON["IDX"] + 0 { print }' "$DB_FILE" > "$tmp" && commit_db "$tmp"; then
    echo "Account deleted successfully."
  else
    rm -f "$tmp"
    echo "Failed to delete account."
  fi
  pause
}

clear_all() {
  local c tmp
  clear
  echo "WARNING! You are going to completely wipe all saved tokens."
  read -r -p "Are you sure? (Y/N): " c
  if [[ $c == [yY] ]]; then
    tmp="$(mktemp "$CONF_DIR/.db.XXXXXX")" || { echo "Database write error."; pause; return; }
    : > "$tmp" && commit_db "$tmp"
    echo "Database cleared successfully."
  else
    echo "Canceled."
  fi
  pause
}

edit_note() {
  choose_account "Select account to edit note:" edit "Enter account number: " || return
  local line l nn tmp
  line="$(sed -n "${CHOICE}p" "$DB_FILE")"
  IFS=$'\t' read -r l _ <<< "$line"
  echo
  echo "Selected account: $(unesc "$l")"
  read -r -p "Enter NEW note (or press Enter to set Empty): " nn
  nn="${nn//$'\t'/ }"
  [[ -z $nn ]] && nn="Empty"
  tmp="$(mktemp "$CONF_DIR/.db.XXXXXX")" || { echo "Database write error."; pause; return; }
  if NN="$nn" IDX="$CHOICE" awk -F'\t' -v OFS='\t' '
       NR == ENVIRON["IDX"] + 0 { $3 = ENVIRON["NN"] }
       { print }
     ' "$DB_FILE" > "$tmp" && commit_db "$tmp"
  then
    echo "Note updated successfully for $(unesc "$l")."
  else
    rm -f "$tmp"
    echo "Failed to update note."
  fi
  pause
}

# ---------- меню ----------

while true; do
  clear
  echo
  echo "  ==================================================="
  echo "  ::               EXBO TOKEN VIEWER "
  echo "  ::  email for questions: sokolnolegit@gmail.com"
  echo "  ==================================================="
  echo
  echo "  :: Prefix: $PREFIX"
  echo "  :: ACTIVE ACCOUNT IN SYSTEM (Press Enter to update):"
  get_current_exbo
  echo
  echo "  ---------------------------------------------------"
  echo
  echo "  :: ACTIONS WITH TOKENS"
  echo "     1. Save current token (Add to database)"
  echo "     2. View saved accounts"
  echo "     3. Switch account (Insert token)"
  echo "     4. Delete specific account"
  echo "     5. Clear database (Wipe all)"
  echo
  echo "  :: EDIT TOOLS"
  echo "     6. Edit note for specific account"
  echo
  echo "  ---------------------------------------------------"
  echo "     0. Exit"
  echo
  read -r -p "   Select option (0-6): " menu_choice
  case "$menu_choice" in
    1) save_token ;;
    2) list_tokens ;;
    3) switch_token ;;
    4) delete_token ;;
    5) clear_all ;;
    6) edit_note ;;
    0) exit 0 ;;
  esac
done
