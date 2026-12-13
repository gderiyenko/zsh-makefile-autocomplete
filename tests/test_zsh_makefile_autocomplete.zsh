#!/usr/bin/env zsh
# Automated unit and interactive ZLE (zpty) tests for zsh-makefile-autocomplete.plugin.zsh

emulate -L zsh
setopt ERR_EXIT NO_UNSET PIPE_FAIL

zmodload zsh/zpty
zmodload zsh/zselect

SCRIPT_DIR=${0:A:h}
REPO_DIR=${SCRIPT_DIR:h}
PLUGIN_FILE="$REPO_DIR/zsh-makefile-autocomplete.plugin.zsh"

integer PASS=0 FAIL=0

pass() {
  (( ++PASS ))
  print -P "%F{green}PASS%f: $1"
}

fail() {
  (( ++FAIL ))
  print -P "%F{red}FAIL%f: $1"
  [[ -n ${2:-} ]] && print -r -- "      $2"
}

assert_eq() {
  local expected=$1 actual=$2 msg=$3
  if [[ $actual == $expected ]]; then
    pass "$msg"
  else
    fail "$msg" "expected=[$expected] actual=[$actual]"
  fi
}

strip_ansi() {
  local s=$1
  setopt LOCAL_OPTIONS EXTENDED_GLOB
  REPLY=${s//$'\e'\[[0-9;?]#([a-zA-Z])/}
}

assert_contains() {
  local haystack=$1 needle=$2 msg=$3
  strip_ansi "$haystack"
  if [[ $REPLY == *"$needle"* ]]; then
    pass "$msg"
  else
    fail "$msg" "expected output to contain [$needle], got: ${(V)REPLY}"
  fi
}

assert_not_contains() {
  local haystack=$1 needle=$2 msg=$3
  strip_ansi "$haystack"
  if [[ $REPLY != *"$needle"* ]]; then
    pass "$msg"
  else
    fail "$msg" "expected output NOT to contain [$needle], got: ${(V)REPLY}"
  fi
}

TMP_ROOT=$(mktemp -d)
trap 'rm -rf "$TMP_ROOT"' EXIT

# ------------------------------------------------------------------------------
# 1. Unit tests: Makefile discovery & target parsing
# ------------------------------------------------------------------------------
print "=== Unit tests ==="

unit_out=$(zsh -f -i -c "
  source '$PLUGIN_FILE'

  # Test 1: missing Makefile
  mkdir -p '$TMP_ROOT/empty'
  cd '$TMP_ROOT/empty'
  if _zma_find_makefile; then
    print 'FIND_EMPTY=found'
  else
    print 'FIND_EMPTY=none'
  fi

  # Test 2: Makefile precedence (GNUmakefile > Makefile)
  mkdir -p '$TMP_ROOT/prec'
  cd '$TMP_ROOT/prec'
  touch Makefile
  _zma_find_makefile && print \"PREC1=\${REPLY:t}\"
  touch GNUmakefile
  _zma_find_makefile && print \"PREC2=\${REPLY:t}\"

  # Test 3: target parsing with descriptions, exclusions, and double-colon rules
  mkdir -p '$TMP_ROOT/parse'
  cd '$TMP_ROOT/parse'
  cat > Makefile << 'MKEOF'
.PHONY: all build test clean
.DEFAULT_GOAL := build
CC := clang
URL = https://example.com/foo
OPT ?= 1
FLAGS += -O2

# Comment line
ifeq (\$(OPT),1)
endif

%.o: %.c
	\$(CC) -c \$<

\$(DYNAMIC):
	@echo dynamic

all: build test ## Build and run all tests
	@echo done

build: ## Compile binary
	@echo building

test unit-test: build ## Run test suite
	@echo testing

clean::
	@rm -rf dist

build:
	@echo duplicate-should-not-repeat
MKEOF

  _zma_parse_makefile \"\$PWD/Makefile\"
  print \"TARGETS=\${(j:,:)_ZMA_TARGETS}\"
  print \"DESC_ALL=\${_ZMA_DESCS[all]:-}\"
  print \"DESC_BUILD=\${_ZMA_DESCS[build]:-}\"
  print \"DESC_CLEAN=\${_ZMA_DESCS[clean]:-}\"
" 2>/dev/null)

typeset -A kv=()
typeset line
for line in ${(f)unit_out}; do
  [[ $line == *=* ]] && kv[${line%%=*}]=${line#*=}
done

assert_eq "none" "${kv[FIND_EMPTY]:-}" "No Makefile detected in empty directory"
assert_eq "Makefile" "${kv[PREC1]:-}" "Detects Makefile"
assert_eq "GNUmakefile" "${kv[PREC2]:-}" "Prefers GNUmakefile over Makefile"
assert_eq "all,build,test,unit-test,clean" "${kv[TARGETS]:-}" "Parses valid targets and excludes specials/vars/patterns/dupes"
assert_eq "Build and run all tests" "${kv[DESC_ALL]:-}" "Extracts ## description for 'all'"
assert_eq "Compile binary" "${kv[DESC_BUILD]:-}" "Extracts ## description for 'build'"
assert_eq "" "${kv[DESC_CLEAN]:-}" "Handles targets without descriptions"

# ------------------------------------------------------------------------------
# 2. Interactive ZLE tests via zpty
# ------------------------------------------------------------------------------
print "\n=== Interactive ZLE tests ==="

start_pty() {
  local workdir=$1
  local zdot="$TMP_ROOT/zdot_$RANDOM"
  mkdir -p "$zdot"
  cat > "$zdot/.zshrc" << EOF
PS1="P> "
setopt NO_BEEP
source "$PLUGIN_FILE"
EOF
  pushd -q "$workdir"
  zpty sh env ZDOTDIR="$zdot" TERM=xterm-256color COLUMNS=80 zsh -i
  popd -q
  zselect -t 40 || true
  local chunk=""
  while zpty -r -t sh chunk; do :; done
}

read_pty() {
  local wait_cs=${1:-35}
  local out="" chunk=""
  local elapsed=0 step=5
  while (( elapsed < wait_cs )); do
    zselect -t $step || true
    (( elapsed += step ))
    while zpty -r -t sh chunk; do out+=$chunk; done
  done
  REPLY=$out
}

stop_pty() {
  zpty -d sh 2>/dev/null || true
}

# Fixture directory with a Makefile
mkdir -p "$TMP_ROOT/proj"
cat > "$TMP_ROOT/proj/Makefile" << 'EOF'
.PHONY: build test clean
build: ## Build the project
	@echo building
test: ## Run unit tests
	@echo testing
clean: ## Remove artifacts
	@echo cleaning
EOF

# Test A: Typing "make " and pausing shows suggestions without job noise
start_pty "$TMP_ROOT/proj"
zpty -w -n sh "make "
read_pty 35
out=$REPLY
assert_contains "$out" "build" "Shows 'build' target after pausing on 'make '"
assert_contains "$out" "Build the project" "Shows target description after pausing"
assert_contains "$out" "test" "Shows 'test' target after pausing"
assert_contains "$out" "clean" "Shows 'clean' target after pausing"
assert_not_contains "$out" "[1]" "No background job control noise"

# Test B: Live filtering when continuing to type after suggestions appear
zpty -w -n sh "t"
read_pty 20
out=$REPLY
assert_contains "$out" "test" "Live filter keeps matching 'test' target"
assert_not_contains "$out" "clean" "Live filter hides non-matching 'clean' target"

# Test C: Pressing Enter clears suggestions cleanly before running command
zpty -w sh "est"
read_pty 60
out=$REPLY
assert_contains "$out" "testing" "Running 'make test' executes normally"
stop_pty

# Test C2: Backspacing past "make" clears suggestions
start_pty "$TMP_ROOT/proj"
zpty -w -n sh "make"
read_pty 35
assert_contains "$REPLY" "Build the project" "Suggestions appear on 'make' without space"
zpty -w -n sh $'\x7f'
read_pty 20
assert_not_contains "$REPLY" "Build the project" "Backspacing past 'make' clears suggestions"
stop_pty

# Test D: Typing "make build" quickly does NOT trigger
start_pty "$TMP_ROOT/proj"
zpty -w -n sh "make build"
read_pty 35
out=$REPLY
assert_not_contains "$out" "Build the project" "Fast typing 'make build' does not trigger suggestions"
assert_not_contains "$out" "Remove artifacts" "Fast typing does not show unrelated targets"
stop_pty

# Test E: Directory without Makefile does NOT trigger
mkdir -p "$TMP_ROOT/nomake"
start_pty "$TMP_ROOT/nomake"
zpty -w -n sh "make "
read_pty 35
out=$REPLY
assert_not_contains "$out" "build" "No suggestions in directory without Makefile"
assert_not_contains "$out" "[1]" "No job noise in directory without Makefile"
stop_pty

# Test F: Plain Makefile without descriptions renders compact columns
mkdir -p "$TMP_ROOT/plain"
cat > "$TMP_ROOT/plain/Makefile" << 'EOF'
alpha:
	@echo alpha
beta:
	@echo beta
gamma:
	@echo gamma
EOF
start_pty "$TMP_ROOT/plain"
zpty -w -n sh "make "
read_pty 35
out=$REPLY
assert_contains "$out" "alpha" "Plain Makefile shows 'alpha'"
assert_contains "$out" "beta" "Plain Makefile shows 'beta'"
assert_contains "$out" "gamma" "Plain Makefile shows 'gamma'"
stop_pty

# Test G: Tab cycles build -> test -> clean -> empty -> build, Shift-Tab reverses, Enter runs selected
start_pty "$TMP_ROOT/proj"
zpty -w -n sh "make"
read_pty 35
assert_contains "$REPLY" "Build the project" "Suggestions appear on 'make' before Tab cycling"

zpty -w -n sh $'\t'
read_pty 20
assert_contains "$REPLY" "build" "1st Tab selects 'build'"

zpty -w -n sh $'\t'
read_pty 20
assert_contains "$REPLY" "test" "2nd Tab switches to 'test'"

zpty -w -n sh $'\t'
read_pty 20
assert_contains "$REPLY" "clean" "3rd Tab switches to 'clean'"

# 4th Tab returns to empty (no target selected -> base buffer 'make')
zpty -w -n sh $'\t'
read_pty 20
# 5th Tab starts circle again -> build
zpty -w -n sh $'\t'
read_pty 20
assert_contains "$REPLY" "build" "5th Tab (after empty wrap) cycles back to 'build'"

# Shift-Tab from 'build' -> empty, then Shift-Tab again -> 'clean'
zpty -w -n sh $'\e[Z'
read_pty 20
zpty -w -n sh $'\e[Z'
read_pty 20
assert_contains "$REPLY" "clean" "Shift-Tab wraps through empty back to 'clean'"

zpty -w -n sh $'\r'
read_pty 60
assert_contains "$REPLY" "cleaning" "Enter runs the Tab-selected 'make clean' target"
stop_pty

# Test G2: Verify 4th Tab truly clears command line back to 'make' (runs default target 'build')
start_pty "$TMP_ROOT/proj"
zpty -w -n sh "make"
read_pty 35
zpty -w -n sh $'\t'
read_pty 15
zpty -w -n sh $'\t'
read_pty 15
zpty -w -n sh $'\t'
read_pty 15
# 4th Tab returns to empty ('make'), so pressing Enter runs default target ('build' -> 'building')
zpty -w -n sh $'\t'
read_pty 15
zpty -w -n sh $'\r'
read_pty 60
assert_contains "$REPLY" "building" "4th Tab returns buffer to 'make' (empty selection) before restarting circle"
stop_pty

# Test H: Tab cycles only among filtered targets after typing a prefix
mkdir -p "$TMP_ROOT/filtered"
cat > "$TMP_ROOT/filtered/Makefile" << 'EOF'
build: ## Build
	@echo building
test-unit: ## Unit tests
	@echo unit-ok
test-e2e: ## E2E tests
	@echo e2e-ok
EOF
start_pty "$TMP_ROOT/filtered"
zpty -w -n sh "make "
read_pty 35
zpty -w -n sh "test"
read_pty 20
zpty -w -n sh $'\t'
read_pty 20
zpty -w -n sh $'\t'
read_pty 20
zpty -w -n sh $'\r'
read_pty 60
assert_contains "$REPLY" "e2e-ok" "Tab cycles through filtered matches and runs 'make test-e2e'"
stop_pty

# Test I: Normal Tab completion still works outside zsh-makefile-autocomplete
start_pty "$TMP_ROOT/proj"
zpty -w -n sh "ls Make"$'\t'
read_pty 25
assert_contains "$REPLY" "Makefile" "Normal Tab completion works when plugin is inactive"
stop_pty

print "\n=== Summary: $PASS passed, $FAIL failed ==="
(( FAIL == 0 ))
