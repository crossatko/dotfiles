#!/bin/bash
# Claude Code PreToolUse hook for the Bash tool.
#
# Blocks file deletion and shell-based file editing, in every permission mode
# (exit 2 blocks even in bypassPermissions/auto). Agents must use the Edit and
# Write tools for file changes, and move unwanted files into a fresh temp dir
# (mv <files> "$(mktemp -d)"/) instead of deleting them.
#
# BEST-EFFORT guard, not a sandbox. It lexes the command (quotes, heredocs,
# $(...), backticks, bash -c) and only looks at words in command position, so
# `git rm`, `grep rm` and `git commit -m "rm"` pass. It cannot catch every
# trick (variables holding command names, scripts that delete, ...). Legit
# cases always have a route: Edit/Write tools, mv to a temp dir, or a script
# file (running `python3 foo.py` is not inspected).
#
# Contract: JSON on stdin (.tool_input.command). Block = reason on stderr and
# exit 2. Allow = exit 0, silent. Any internal error fails OPEN (exit 0).

command -v jq >/dev/null 2>&1 || exit 0
command -v python3 >/dev/null 2>&1 || exit 0

input=$(cat) || exit 0
cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null) || exit 0
[ -n "$cmd" ] || exit 0

read -r -d '' PY <<'PYEOF'
import os, posixpath, re, sys

DEL = ('Blocked: no deleting files. Move them instead: '
       'mv <files> "$(mktemp -d)"/ . git worktree remove / git branch -d are fine.')
EDIT = 'Blocked: no editing files from the shell. Use the Edit tool (or Write for new files).'
REDIR = ('Blocked: no writing files with shell redirects/tee. Use the Write tool. '
         'Redirects to /tmp or /dev/null are fine.')

TMPVARS = set()   # shell variables assigned from mktemp or /tmp paths


class Cmd:
    def __init__(self):
        self.words = []
        self.redirs = []     # file targets of write redirects
        self.heredocs = []   # heredoc bodies attached to this command


class Lexer:
    """Small shell lexer. Collects every simple command (also inside $(...),
    backticks, process substitution) into `out`."""

    def __init__(self, s, i, out):
        self.s, self.i, self.out = s, i, out

    # -- word / command bookkeeping
    def addw(self, t, quoted=False):
        if self.parts is None:
            self.parts = []
            self.q = False
        self.parts.append(t)
        self.q = self.q or quoted

    def sep(self):
        self.endword()
        self.pend = None
        self.cur = Cmd()
        self.out.append(self.cur)

    def endword(self):
        if self.parts is None:
            return
        text = ''.join(self.parts)
        self.parts = None
        op, self.pend = self.pend, None
        if op is None:
            self.cur.words.append(text)
        elif op == 'w':
            self.cur.redirs.append(text)
        elif op == 'dup':
            if not re.fullmatch(r'\d+|-', text):
                self.cur.redirs.append(text)
        elif op in ('hd', 'hdt'):
            self.hd.append((self.cur, text, op == 'hdt'))

    def read_heredocs(self):
        s, n = self.s, len(self.s)
        for cmd, delim, strip in self.hd:
            body = []
            while self.i < n:
                j = s.find('\n', self.i)
                if j < 0:
                    j = n
                line = s[self.i:j]
                self.i = min(j + 1, n)
                if (line.lstrip('\t') if strip else line) == delim:
                    break
                body.append(line)
            cmd.heredocs.append('\n'.join(body))
        self.hd = []

    # -- nested constructs; return the index after the construct
    def sub_at(self, i):
        s = self.s
        if s.startswith('$((', i):          # arithmetic: skip, no commands
            depth, j = 0, i + 2
            while j < len(s):
                if s[j] == '(':
                    depth += 1
                elif s[j] == ')':
                    depth -= 1
                    if depth == 0:
                        break
                j += 1
            return min(j + 1, len(s))
        return Lexer(s, i + 2, self.out).run(True)

    def bt(self, i):
        s, j = self.s, i + 1
        while j < len(s) and s[j] != '`':
            j += 2 if s[j] == '\\' else 1
        Lexer(s[i + 1:j], 0, self.out).run(False)
        return min(j + 1, len(s))

    def dq(self):
        s, n, i, buf = self.s, len(self.s), self.i + 1, []
        while i < n and s[i] != '"':
            c = s[i]
            if c == '\\' and i + 1 < n:
                buf.append(s[i + 1] if s[i + 1] in '"\\$`' else s[i:i + 2])
                i += 2
            elif s.startswith('$(', i):
                j = self.sub_at(i)
                buf.append(s[i:j])
                i = j
            elif c == '`':
                j = self.bt(i)
                buf.append(s[i:j])
                i = j
            else:
                buf.append(c)
                i += 1
        self.addw(''.join(buf), True)
        self.i = i + 1

    def redir(self):
        s, i = self.s, self.i
        c = s[i]
        c0 = list(self.cur.words)
        while c0 and c0[0] in KEYWORDS:
            c0.pop(0)
        if c0 and c0[0] == '[[' and ']]' not in c0:   # [[ a > b ]]: comparison
            self.addw(c)
            self.i += 1
            return
        if s.startswith(('<(', '>('), i):              # process substitution
            j = Lexer(s, i + 2, self.out).run(True)
            self.addw(s[i:j], True)
            self.i = j
            return
        if self.parts is not None and not self.q and ''.join(self.parts).isdigit():
            self.parts = None                          # fd prefix like 2>
        else:
            self.endword()
        if c == '>':
            op, k = 'w', 1
            if s.startswith(('>>', '>|'), i):
                k = 2
            elif s.startswith('>&', i):
                op, k = 'dup', 2
        else:
            op, k = 'r', 1
            if s.startswith('<<<', i):
                k = 3
            elif s.startswith('<<-', i):
                op, k = 'hdt', 3
            elif s.startswith('<<', i):
                op, k = 'hd', 2
            elif s.startswith('<&', i):
                k = 2
            elif s.startswith('<>', i):
                op, k = 'w', 2
        self.pend = op
        self.i = i + k

    def run(self, sub):
        s, n = self.s, len(self.s)
        self.cur = Cmd()
        self.out.append(self.cur)
        self.parts, self.q, self.pend, self.hd = None, False, None, []
        depth = ext = 0
        while self.i < n:
            i = self.i
            c = s[i]
            if c == '\\':
                if i + 1 < n and s[i + 1] == '\n':
                    self.i += 2
                    continue
                self.addw(s[i + 1] if i + 1 < n else '', True)
                self.i += 2
            elif c == "'":
                j = s.find("'", i + 1)
                if j < 0:
                    j = n
                self.addw(s[i + 1:j], True)
                self.i = j + 1
            elif c == '"':
                self.dq()
            elif c == '$' and s.startswith('$(', i):
                j = self.sub_at(i)
                self.addw(s[i:j], True)
                self.i = j
            elif c == '$' and s.startswith('${', i):     # ${x//>/}: one word part
                d, j = 0, i + 1
                while j < n:
                    if s[j] == '{':
                        d += 1
                    elif s[j] == '}':
                        d -= 1
                        if d == 0:
                            break
                    j += 1
                j = min(j + 1, n)
                self.addw(s[i:j], True)
                self.i = j
            elif c == '$' and s.startswith("$'", i):     # ANSI-C quoting
                j = i + 2
                while j < n and s[j] != "'":
                    j += 2 if s[j] == '\\' else 1
                self.addw(s[i + 2:j], True)
                self.i = min(j + 1, n)
            elif c == '`':
                j = self.bt(i)
                self.addw(s[i:j], True)
                self.i = j
            elif c == '#' and self.parts is None:
                j = s.find('\n', i)
                self.i = n if j < 0 else j
            elif c in ' \t':
                self.endword()
                self.i += 1
            elif c == '\n':
                self.sep()
                self.i += 1
                if self.hd:
                    self.read_heredocs()
            elif c == ';' or c == '|':
                self.sep()
                self.i += 1
            elif c == '&':
                if s.startswith('&>', i):
                    self.endword()
                    self.pend = 'w'
                    self.i += 3 if s.startswith('&>>', i) else 2
                else:
                    self.sep()
                    self.i += 1
            elif c == '(':
                if self.parts is not None:             # extglob like @(a|b)
                    ext += 1
                    self.addw(c)
                    self.i += 1
                elif s.startswith('((', i) and all(
                        w in KEYWORDS or w == 'for' for w in self.cur.words):
                    d, j = 0, i
                    while j < n:                       # (( arithmetic )): skip
                        if s[j] == '(':
                            d += 1
                        elif s[j] == ')':
                            d -= 1
                            if d == 0:
                                break
                        j += 1
                    self.i = min(j + 1, n)
                else:
                    depth += 1
                    self.sep()
                    self.i += 1
            elif c == ')':
                if ext > 0:
                    ext -= 1
                    self.addw(c)
                    self.i += 1
                elif depth > 0:
                    depth -= 1
                    self.sep()
                    self.i += 1
                elif sub:
                    self.endword()
                    self.i += 1
                    return self.i
                else:
                    self.sep()
                    self.i += 1
            elif c in '<>':
                self.redir()
            else:
                self.addw(c)
                self.i += 1
        self.endword()
        return self.i


# ---------------------------------------------------------------- analysis
KEYWORDS = {'then', 'do', 'else', 'elif', 'if', 'while', 'until', '!', '{', '}',
            'builtin', 'nohup', 'time'}
ASSIGN = re.compile(r'^[A-Za-z_][A-Za-z0-9_]*=')
XARGS_ARG = {'-I', '-n', '-P', '-d', '-L', '-s', '-E', '-a', '-i'}
INTERP = re.compile(r'^(python[0-9]*(\.[0-9]+)*|pypy3?|node|nodejs|bun|deno|ruby|perl)$')
SHELLS = {'bash', 'sh', 'zsh', 'dash', 'ksh', 'ash'}
DELETERS = {'rm', 'rmdir', 'unlink', 'shred', 'truncate'}


def resolve(words):
    """Skip wrappers and assignments; return (command name, args) or None."""
    i, n = 0, len(words)
    while i < n:
        w = words[i]
        base = posixpath.basename(w)
        if ASSIGN.match(w) or base in KEYWORDS:
            i += 1
        elif base in ('sudo', 'doas'):
            i += 1
            while i < n and words[i].startswith('-'):
                i += 2 if words[i] in ('-u', '-g', '-h', '-p', '-C', '-D', '-r', '-t', '-U', '-R') else 1
        elif base == 'env':
            i += 1
            while i < n and (words[i].startswith('-') or ASSIGN.match(words[i])):
                i += 2 if words[i] in ('-u', '-C', '-S') else 1
        elif base == 'command':
            i += 1
            if i < n and words[i] in ('-v', '-V'):
                return None
            while i < n and words[i].startswith('-'):
                i += 1
        elif base == 'exec':
            i += 1
            while i < n and words[i].startswith('-'):
                i += 2 if words[i] == '-a' else 1
        elif base in ('nice', 'ionice', 'stdbuf', 'setsid', 'chrt'):
            i += 1
            while i < n and words[i].startswith('-'):
                i += 2 if words[i] in ('-n', '-c', '-p') else 1
        elif base == 'timeout':
            i += 1
            while i < n and words[i].startswith('-'):
                i += 2 if words[i] in ('-s', '-k') else 1
            i += 1                                     # the duration
        elif base == 'xargs':
            i += 1
            while i < n and words[i].startswith('-'):
                i += 2 if words[i] in XARGS_ARG else 1
        else:
            return base, words[i + 1:]
    return None


def allowed(t):
    if not t:
        return True
    if t in ('/dev/null', '/dev/stdout', '/dev/stderr', '/dev/tty') \
            or t.startswith(('/dev/fd/', '/proc/self/fd/')):
        return True
    if re.match(r'^(\$\{?(TMPDIR|XDG_RUNTIME_DIR)\}?|\$\(\s*mktemp|`\s*mktemp)', t):
        return True
    m = re.match(r'^\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?', t)
    if m and m.group(1) in TMPVARS:
        return True
    if t.startswith(('/tmp/', '/var/tmp/')):
        fixed = t.split('$', 1)[0]                     # part before any expansion
        return '..' not in fixed.split('/') and \
            posixpath.normpath(fixed).startswith(('/tmp', '/var/tmp'))
    return False


WRITE_PATTERNS = [
    r'\bopen\s*\((?:[^()]|\([^()]*\))*?,\s*(?:mode\s*=\s*)?[\'"][rbtU]*[wax+][rbtU+]*[\'"]',
    r'\bopen\s*\((?:[^()]|\([^()]*\))*?\bmode\s*=\s*[\'"][rbtU]*[wax+]',
    r'\.write_text\(', r'\.write_bytes\(',
    r'\bfileinput\b.*inplace',
    r'writeFileSync|writeFile\(|appendFileSync|appendFile\(|createWriteStream',
    r'\b(File|IO)\.(write|binwrite)\b',
]
DELETE_PATTERNS = [
    r'\bos\.(remove|unlink|rmdir|removedirs|truncate)\b', r'\bshutil\.rmtree\b',
    r'\.unlink\(', r'\.rmdir\(',
    r'unlinkSync|rmSync|rmdirSync|\bfs\.(rm|rmdir|unlink)\(',
    r'\bFile\.(delete|unlink)\b', r'\bFileUtils\.(rm|rm_r|rm_rf|rm_f|remove)',
    r'\b(system|popen|run|call|check_call|check_output|Popen|execSync|spawnSync|execFileSync)'
    r'\s*\(\s*(\[\s*)?[\'"](rm|rmdir|unlink|shred)\b',
]
PERL_PATTERNS = [
    r'\bunlink\b', r'\brmtree\b|\bremove_tree\b',
]
PERL_WRITE = r'\bopen\s*\(?[^,;]*,\s*[\'"]\s*\+?>'


def code_writes(name, code):
    """Return the block message for interpreter code, or None."""
    dels = DELETE_PATTERNS + (PERL_PATTERNS if name == 'perl' else [])
    if any(re.search(p, code, re.S) for p in dels):
        return DEL
    pats = WRITE_PATTERNS + ([PERL_WRITE] if name == 'perl' else [])
    if any(re.search(p, code, re.S) for p in pats):
        return EDIT + ' (interpreter code writes files)'
    return None


def inline_code(name, args, cmd):
    """Return inline code strings handed to an interpreter."""
    codes, i, positional = [], 0, False
    if name.startswith(('python', 'pypy')):
        flag = re.compile(r'^-[A-Za-z]*c$')
    elif name in ('node', 'nodejs', 'bun'):
        flag = re.compile(r'^(-[A-Za-z]*[ep]|--eval|--print)$')
    elif name == 'deno':
        flag = re.compile(r'^(eval|--eval)$')
    else:
        flag = re.compile(r'^-[A-Za-z]*[eE]$')
    while i < len(args):
        a = args[i]
        if flag.match(a) and i + 1 < len(args):
            codes.append(args[i + 1])
            i += 2
        elif a == '-m' and name.startswith('python'):
            positional = True
            i += 2
        elif a.startswith('-') and a != '-':
            i += 1
        else:
            if not codes:
                positional = positional or a != '-'
            i += 1
    if not codes and not positional:
        codes.extend(cmd.heredocs)
    return codes


def check_simple(name, args, cmd, depth):
    if name in DELETERS:
        return DEL
    if name == 'find':
        if '-delete' in args:
            return DEL
        for j, a in enumerate(args):
            if a in ('-exec', '-execdir', '-ok', '-okdir'):
                k = j + 1
                while k < len(args) and args[k] not in (';', '+'):
                    k += 1
                r = resolve(args[j + 1:k])
                if r:
                    res = check_simple(r[0], r[1], Cmd(), depth)
                    if res:
                        return res
    if name == 'git':
        k = 0
        while k < len(args) and args[k].startswith('-'):
            k += 2 if args[k] in ('-C', '-c') else 1
        if k < len(args) and args[k] == 'clean':
            rest = args[k + 1:]
            force = any(a == '--force' or re.fullmatch(r'-[A-Za-z]*f[A-Za-z]*', a) for a in rest)
            dry = any(a == '--dry-run' or re.fullmatch(r'-[A-Za-z]*n[A-Za-z]*', a) for a in rest)
            if force and not dry:
                return DEL
    if name == 'sed':
        for a in args:
            if a.startswith('--in-place') or re.match(r'^-[nEsrzu]*i', a):
                return EDIT
    if name in ('awk', 'gawk') and any(a == 'inplace' for a in args):
        return EDIT
    if name in ('perl', 'ruby'):
        if any(re.match(r'^-[plnaswcCtTuUxX0-9]*i', a) for a in args):
            return EDIT
    if INTERP.match(name):
        for code in inline_code(name, args, cmd):
            r = code_writes(name, code)
            if r:
                return r
    if name == 'tee':
        for a in args:
            if (not a.startswith('-') or a == '-') and a != '-' and not allowed(a):
                return REDIR
    if name == 'dd':
        for a in args:
            if a.startswith('of=') and not allowed(a[3:]):
                return REDIR
    if name in SHELLS:
        for j, a in enumerate(args):
            if re.fullmatch(r'-[A-Za-z]*c', a) and j + 1 < len(args):
                return check(args[j + 1], depth + 1)
        if not any(re.fullmatch(r'-[A-Za-z]*c', a) for a in args) and \
                not any(not a.startswith('-') for a in args):
            for body in cmd.heredocs:                  # bash <<'EOF' / bash -s <<EOF
                r = check(body, depth + 1)
                if r:
                    return r
    if name == 'eval':
        return check(' '.join(args), depth + 1)
    return None


def check(cmdstr, depth=0):
    if depth > 4:
        return None
    out = []
    Lexer(cmdstr, 0, out).run(False)
    for c in out:                                      # tmp-dir variables
        for w in c.words:
            m = re.match(r'^([A-Za-z_][A-Za-z0-9_]*)=(.*)$', w, re.S)
            if m and re.match(r'^(\$\(\s*mktemp|`\s*mktemp|/tmp/|\$\{?TMPDIR)', m.group(2)):
                TMPVARS.add(m.group(1))
    for c in out:
        if any(not allowed(t) for t in c.redirs):
            return REDIR
        res = resolve(c.words)
        if res:
            r = check_simple(res[0], res[1], c, depth)
            if r:
                return r
    return None


try:
    reason = check(sys.stdin.read())
    if reason:
        print(reason)
except Exception:
    pass
PYEOF

reason=$(printf '%s' "$cmd" | python3 -I -c "$PY" 2>/dev/null) || exit 0
if [ -n "$reason" ]; then
  printf '%s\n' "$reason" >&2
  exit 2
fi
exit 0
