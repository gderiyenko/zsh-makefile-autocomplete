# zsh-makefile-autocomplete.plugin.zsh
# Zsh plugin that suggests and autocompletes Makefile targets below your prompt
# when typing "make " in a directory containing a Makefile.

# Bail out in non-interactive shells or if already loaded.
[[ -o interactive ]] || return 0
(( ${+_ZMA_LOADED} )) && return 0
typeset -g _ZMA_LOADED=1

# Load optional zsh modules (gracefully degrade if unavailable).
zmodload zsh/zselect 2>/dev/null
zmodload zsh/stat 2>/dev/null
autoload -Uz add-zle-hook-widget

# ------------------------------------------------------------------------------
# Configuration (override in ~/.zshrc before or after sourcing)
# ------------------------------------------------------------------------------
: "${ZSH_MAKEFILE_AUTOCOMPLETE_DELAY:=0.1}"              # Idle delay in seconds before showing suggestions
: "${ZSH_MAKEFILE_AUTOCOMPLETE_MAX_ITEMS:=20}"           # Max targets to display
: "${ZSH_MAKEFILE_AUTOCOMPLETE_STYLE:=fg=8}"             # Highlight style for suggestion text
: "${ZSH_MAKEFILE_AUTOCOMPLETE_TARGET_STYLE:=fg=6}"      # Highlight style for target names (with descriptions)
: "${ZSH_MAKEFILE_AUTOCOMPLETE_SELECTED_STYLE:=standout}" # Highlight style for Tab-selected target

# ------------------------------------------------------------------------------
# Internal state
# ------------------------------------------------------------------------------
typeset -g  _ZMA_TIMER_FD=""
typeset -gi _ZMA_ACTIVE=0
typeset -gi _ZMA_CYCLING=0
typeset -gi _ZMA_SELECTED=0
typeset -g  _ZMA_FILTER_PREFIX=""
typeset -g  _ZMA_BASE_BUFFER=""
typeset -ga _ZMA_MATCHES=()
typeset -g  _ZMA_LAST_BUFFER=""
typeset -gi _ZMA_LAST_CURSOR=-1
typeset -g  _ZMA_OWNED_POSTDISPLAY=""

# Target cache keyed by "<path>:<mtime>"
typeset -g  _ZMA_CACHE_KEY=""
typeset -ga _ZMA_TARGETS=()
typeset -gA _ZMA_DESCS=()

# ------------------------------------------------------------------------------
# Makefile discovery & parsing
# ------------------------------------------------------------------------------
_zma_find_makefile() {
  local candidate
  for candidate in GNUmakefile Makefile makefile; do
    if [[ -f $PWD/$candidate && -r $PWD/$candidate ]]; then
      REPLY=$PWD/$candidate
      return 0
    fi
  done
  REPLY=""
  return 1
}

_zma_parse_makefile() {
  local file=$1
  local mtime="" cache_key=""

  if (( $+builtins[zstat] )); then
    zstat -A mtime +mtime -- "$file" 2>/dev/null
    mtime=${mtime[1]}
  else
    mtime=$(stat -f %m "$file" 2>/dev/null || stat -c %Y "$file" 2>/dev/null)
  fi

  cache_key="${file}:${mtime}"
  if [[ $cache_key == $_ZMA_CACHE_KEY ]]; then
    return 0
  fi

  _ZMA_CACHE_KEY=$cache_key
  _ZMA_TARGETS=()
  _ZMA_DESCS=()

  local target desc
  while IFS=$'\t' read -r target desc; do
    [[ -z $target ]] && continue
    _ZMA_TARGETS+=("$target")
    if [[ -n $desc ]]; then
      _ZMA_DESCS[$target]=$desc
    fi
  done < <(
    LC_ALL=C awk '
      /^[[:space:]]*#/ { next }
      /^[[:space:]]/   { next }
      /^[A-Za-z0-9_.\/ -]+:[[:space:]]*[^=]/ || /^[A-Za-z0-9_.\/ -]+:$/ || /^[A-Za-z0-9_.\/ -]+::/ {
        line = $0
        # Reject variable assignments like FOO := bar or FOO ::= bar
        if (line ~ /^[[:space:]]*[^:]+[[:space:]]*:+[?+!]?=/) next

        # Extract optional ## description comment
        desc = ""
        if (index(line, "##") > 0) {
          desc = substr(line, index(line, "##") + 2)
          sub(/^[[:space:]]+/, "", desc)
          sub(/[[:space:]]+$/, "", desc)
        }

        # Extract left-hand side before first colon
        lhs = substr(line, 1, index(line, ":") - 1)
        sub(/[[:space:]]+$/, "", lhs)

        n = split(lhs, targets, /[[:space:]]+/)
        for (i = 1; i <= n; i++) {
          t = targets[i]
          if (t == "") continue
          # Skip special dot targets, pattern rules, variable expansions, and directives
          if (t ~ /^\./ || t ~ /%/ || t ~ /\$/ || t ~ /=/) continue
          if (t ~ /^(ifeq|ifneq|ifdef|ifndef|else|endif|include|-include|sinclude|export|unexport|define|endef|override|private|vpath)$/) continue
          if (!(t in seen)) {
            seen[t] = 1
            print t "\t" desc
          } else if (desc != "" && !(t in has_desc)) {
            has_desc[t] = 1
          }
        }
      }
    ' "$file" 2>/dev/null
  )
}

# ------------------------------------------------------------------------------
# Formatting & display
# ------------------------------------------------------------------------------
_zma_clear_highlights() {
  region_highlight=( ${region_highlight:#*memo=zsh-makefile-autocomplete*} )
}

_zma_clear() {
  if (( _ZMA_ACTIVE )); then
    if [[ $POSTDISPLAY == $_ZMA_OWNED_POSTDISPLAY ]]; then
      POSTDISPLAY=""
    fi
    _ZMA_OWNED_POSTDISPLAY=""
    _zma_clear_highlights
    _ZMA_ACTIVE=0
    _ZMA_SELECTED=0
    _ZMA_FILTER_PREFIX=""
    _ZMA_BASE_BUFFER=""
    _ZMA_MATCHES=()
  fi
}

_zma_render() {
  local prefix=${1:-}
  local -a matched=()
  local t has_descs=0

  for t in "${_ZMA_TARGETS[@]}"; do
    if [[ -z $prefix || $t == ${prefix}* ]]; then
      matched+=("$t")
      [[ -n ${_ZMA_DESCS[$t]} ]] && has_descs=1
    fi
  done

  if (( ${#matched} == 0 )); then
    _zma_clear
    return 0
  fi

  local max_items=${ZSH_MAKEFILE_AUTOCOMPLETE_MAX_ITEMS:-20}
  local total=${#matched}
  local truncated=0
  if (( total > max_items )); then
    matched=( "${matched[@]:0:$max_items}" )
    truncated=$(( total - max_items ))
  fi

  _ZMA_FILTER_PREFIX=$prefix
  _ZMA_MATCHES=( "${matched[@]}" )

  local out=""
  local -a hl_entries=()
  local base_offset=${#BUFFER}
  local pos=0 idx=0

  if (( has_descs )); then
    # Aligned one-per-line layout when targets have ## descriptions
    local max_len=0
    for t in "${matched[@]}"; do
      (( ${#t} > max_len )) && max_len=${#t}
    done
    local pad_width=$(( max_len + 2 ))

    local desc pad t_style
    for t in "${matched[@]}"; do
      (( ++idx ))
      desc=${_ZMA_DESCS[$t]}
      out+=$'\n  '
      pos=$(( base_offset + ${#out} ))
      out+=$t
      if (( idx == _ZMA_SELECTED )); then
        t_style=$ZSH_MAKEFILE_AUTOCOMPLETE_SELECTED_STYLE
      else
        t_style=$ZSH_MAKEFILE_AUTOCOMPLETE_TARGET_STYLE
      fi
      hl_entries+=("${pos} $(( pos + ${#t} )) ${t_style},memo=zsh-makefile-autocomplete")
      if [[ -n $desc ]]; then
        printf -v pad '%*s' $(( pad_width - ${#t} )) ''
        local desc_start=$(( base_offset + ${#out} + ${#pad} ))
        out+="${pad}${desc}"
        hl_entries+=("${desc_start} $(( base_offset + ${#out} )) ${ZSH_MAKEFILE_AUTOCOMPLETE_STYLE},memo=zsh-makefile-autocomplete")
      fi
    done
  else
    # Compact multi-column layout fitting terminal width
    local cols=${COLUMNS:-80}
    local max_len=0
    for t in "${matched[@]}"; do
      (( ${#t} > max_len )) && max_len=${#t}
    done
    local col_width=$(( max_len + 2 ))
    local num_cols=$(( (cols - 2) / col_width ))
    (( num_cols < 1 )) && num_cols=1

    local col=0 pad t_style
    for t in "${matched[@]}"; do
      if (( col == 0 )); then
        out+=$'\n  '
      fi
      (( ++idx ))
      pos=$(( base_offset + ${#out} ))
      out+=$t
      if (( idx == _ZMA_SELECTED )); then
        t_style=$ZSH_MAKEFILE_AUTOCOMPLETE_SELECTED_STYLE
      else
        t_style=$ZSH_MAKEFILE_AUTOCOMPLETE_STYLE
      fi
      hl_entries+=("${pos} $(( pos + ${#t} )) ${t_style},memo=zsh-makefile-autocomplete")
      (( ++col ))
      if (( col >= num_cols )); then
        col=0
      elif (( idx < ${#matched} )); then
        printf -v pad '%*s' $(( col_width - ${#t} )) ''
        out+=$pad
      fi
    done
  fi

  if (( truncated > 0 )); then
    local more_line=$'\n  … and '"${truncated} more"
    local more_start=$(( base_offset + ${#out} ))
    out+=$more_line
    hl_entries+=("${more_start} $(( base_offset + ${#out} )) ${ZSH_MAKEFILE_AUTOCOMPLETE_STYLE},memo=zsh-makefile-autocomplete")
  fi

  _zma_clear_highlights
  POSTDISPLAY=$out
  _ZMA_OWNED_POSTDISPLAY=$out
  region_highlight+=( "${hl_entries[@]}" )
  _ZMA_ACTIVE=1
}

# ------------------------------------------------------------------------------
# Async idle timer using zle -F
# ------------------------------------------------------------------------------
_zma_cancel_timer() {
  if [[ -n $_ZMA_TIMER_FD ]]; then
    zle -F $_ZMA_TIMER_FD 2>/dev/null
    local fd=$_ZMA_TIMER_FD
    exec {fd}<&- 2>/dev/null
    _ZMA_TIMER_FD=""
  fi
}

_zma_timer_callback() {
  local fd=$1
  zle -F $fd 2>/dev/null
  exec {fd}<&- 2>/dev/null
  [[ $_ZMA_TIMER_FD == $fd ]] && _ZMA_TIMER_FD=""

  # Only display if user is still sitting at "make" or "make " with cursor at end.
  if [[ ( $BUFFER == "make" || $BUFFER == "make " ) && $CURSOR == ${#BUFFER} ]]; then
    local REPLY=""
    if _zma_find_makefile; then
      _zma_parse_makefile "$REPLY"
      _ZMA_SELECTED=0
      _ZMA_BASE_BUFFER=$BUFFER
      _zma_render ""
      zle -R
    fi
  fi
}
zle -N _zma_timer_callback

_zma_start_timer() {
  _zma_cancel_timer
  setopt LOCAL_OPTIONS NO_NOTIFY NO_MONITOR

  local delay=${ZSH_MAKEFILE_AUTOCOMPLETE_DELAY:-0.1}
  local centisecs=$(( delay * 100 ))
  centisecs=${centisecs%.*}
  (( centisecs < 1 )) && centisecs=1

  if (( $+builtins[zselect] )); then
    exec {_ZMA_TIMER_FD}< <(zselect -t $centisecs 2>/dev/null; print -r -- ok)
  else
    exec {_ZMA_TIMER_FD}< <(sleep "$delay" 2>/dev/null; print -r -- ok)
  fi
  zle -F -w $_ZMA_TIMER_FD _zma_timer_callback
}

# ------------------------------------------------------------------------------
# Tab / Shift-Tab cycling between suggested targets
# ------------------------------------------------------------------------------
_zma_cycle() {
  local dir=${1:-1}
  local count=${#_ZMA_MATCHES}
  (( count == 0 )) && return 0

  # Save the pre-Tab buffer when starting a cycle from unselected state.
  if (( _ZMA_SELECTED == 0 )); then
    _ZMA_BASE_BUFFER=$BUFFER
  fi

  # Cycle through 0 (empty/base buffer) -> 1..count -> 0 -> ...
  local ring=$(( count + 1 ))
  _ZMA_SELECTED=$(( ((_ZMA_SELECTED + dir) % ring + ring) % ring ))

  _ZMA_CYCLING=1
  if (( _ZMA_SELECTED == 0 )); then
    BUFFER=$_ZMA_BASE_BUFFER
  else
    BUFFER="make ${_ZMA_MATCHES[$_ZMA_SELECTED]}"
  fi
  CURSOR=${#BUFFER}
  _ZMA_LAST_BUFFER=$BUFFER
  _ZMA_LAST_CURSOR=$CURSOR
  _zma_render "$_ZMA_FILTER_PREFIX"
  _ZMA_CYCLING=0
  zle -R
}

# Preserve existing Tab / Shift-Tab bindings to delegate when inactive.
typeset -g _ZMA_ORIG_TAB_WIDGET=""
_ZMA_ORIG_TAB_WIDGET=$(bindkey '^I' 2>/dev/null)
_ZMA_ORIG_TAB_WIDGET=${_ZMA_ORIG_TAB_WIDGET##* }
if [[ -z $_ZMA_ORIG_TAB_WIDGET || $_ZMA_ORIG_TAB_WIDGET == _zma_tab || $_ZMA_ORIG_TAB_WIDGET == "undefined-key" ]]; then
  _ZMA_ORIG_TAB_WIDGET="expand-or-complete"
fi

typeset -g _ZMA_ORIG_BTAB_WIDGET=""
_ZMA_ORIG_BTAB_WIDGET=$(bindkey '^[[Z' 2>/dev/null)
_ZMA_ORIG_BTAB_WIDGET=${_ZMA_ORIG_BTAB_WIDGET##* }
if [[ -z $_ZMA_ORIG_BTAB_WIDGET || $_ZMA_ORIG_BTAB_WIDGET == _zma_btab || $_ZMA_ORIG_BTAB_WIDGET == "undefined-key" ]]; then
  _ZMA_ORIG_BTAB_WIDGET="reverse-menu-complete"
fi

_zma_tab() {
  if (( _ZMA_ACTIVE && ${#_ZMA_MATCHES} > 0 )); then
    _zma_cycle 1
  else
    zle "$_ZMA_ORIG_TAB_WIDGET"
  fi
}
zle -N _zma_tab

_zma_btab() {
  if (( _ZMA_ACTIVE && ${#_ZMA_MATCHES} > 0 )); then
    _zma_cycle -1
  elif (( $+widgets[$_ZMA_ORIG_BTAB_WIDGET] )); then
    zle "$_ZMA_ORIG_BTAB_WIDGET"
  fi
}
zle -N _zma_btab

bindkey '^I' _zma_tab
bindkey '^[[Z' _zma_btab
[[ -n ${terminfo[kcbt]:-} ]] && bindkey "${terminfo[kcbt]}" _zma_btab

# ------------------------------------------------------------------------------
# ZLE hooks
# ------------------------------------------------------------------------------
_zma_pre_redraw() {
  # Ignore redraws initiated by Tab cycling or where the command line hasn't changed.
  if (( _ZMA_CYCLING )); then
    return 0
  fi
  if [[ $BUFFER == $_ZMA_LAST_BUFFER && $CURSOR == $_ZMA_LAST_CURSOR ]]; then
    return 0
  fi
  _ZMA_LAST_BUFFER=$BUFFER
  _ZMA_LAST_CURSOR=$CURSOR

  _zma_cancel_timer

  if [[ ( $BUFFER == "make" || $BUFFER == "make " ) && $CURSOR == ${#BUFFER} ]]; then
    local REPLY=""
    if ! _zma_find_makefile; then
      _zma_clear
      return 0
    fi
    if (( _ZMA_ACTIVE )); then
      # Already active (e.g. typed space after "make" or backspaced from "make b"): refresh immediately
      _ZMA_SELECTED=0
      _ZMA_BASE_BUFFER=$BUFFER
      _zma_parse_makefile "$REPLY"
      _zma_render ""
    else
      _zma_start_timer
    fi
  elif (( _ZMA_ACTIVE )) && [[ $BUFFER == make\ * && $CURSOR == ${#BUFFER} ]]; then
    local prefix=${BUFFER#make }
    if [[ $prefix != *" "* ]]; then
      _ZMA_SELECTED=0
      _ZMA_BASE_BUFFER=$BUFFER
      _zma_render "$prefix"
    else
      _zma_clear
    fi
  else
    _zma_clear
  fi
}

_zma_line_finish() {
  _zma_cancel_timer
  _zma_clear
  _ZMA_LAST_BUFFER=""
  _ZMA_LAST_CURSOR=-1
}

_zma_line_init() {
  _zma_cancel_timer
  _zma_clear
  _ZMA_LAST_BUFFER=""
  _ZMA_LAST_CURSOR=-1
}

add-zle-hook-widget line-pre-redraw _zma_pre_redraw
add-zle-hook-widget line-finish     _zma_line_finish
add-zle-hook-widget line-init       _zma_line_init
