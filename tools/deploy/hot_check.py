#!/usr/bin/env python3
"""Classify the change between two commits for a running server: HOT (the changed modules can be
loaded into the running node) or RESTART (with the reasons). docs/deploy/hot-deploy.md is the runbook.

    python3 tools/deploy/hot_check.py OLD NEW                  # from the repository root
    python3 tools/deploy/hot_check.py --repo DIR --target release --json OLD NEW

OLD is the commit the server runs (the `build` of /health), NEW the one to deploy. Exit status: 0 HOT,
3 RESTART, 2 error (an unknown commit, no git). Only git and the standard library are used, so a copy
of this one file runs anywhere the repository is.

RESTART when the diff touches what a running node cannot take in by loading modules:

* config/, mix.exs or mix.lock (configuration, applications, dependencies), mise.toml, rel/;
* database migrations and seeds (apps/*/priv/repo/);
* static game data (apps/bezgelor_data/priv/): loaded once, into ETS by BezgelorData.Store at start
  or into a module's cache on first use;
* native code (NIFs, ports, @on_load);
* supervision: application modules, supervisors (`application.ex`, `*supervisor*.ex`, `use Supervisor`);
* the shape of state that running processes hold: a changed `defstruct` (or Ecto schema fields) of
  any module, and in a process module (GenServer, :gen_statem, Agent) a change to init/1 or the
  functions it calls, a state key the old code never used, a removed or changed message clause,
  or the `use GenServer` options. A packet struct counts only when a process module keeps it in
  its own struct;
* modules that fill a table at start (ETS, or :persistent_term read without a default) when the
  code that fills it changes;
* for a release: portal assets and protocol implementations (the consolidated protocols and the
  digested assets are fixed in the release).

HOT otherwise, with the modules whose code changes. Changes that are only comments, @doc text or
typespecs change no module. Tests, docs, tools and deploy scripts are not part of the running
server. A process module that changed without any of the state signals above is listed under
"review": the check is a heuristic over the source, so read those changes before a hot load.
"""
import argparse
import json
import os
import re
import subprocess
import sys

HOT = 'HOT'
RESTART = 'RESTART'
EXIT = {HOT: 0, RESTART: 3}

# -- paths -----------------------------------------------------------------------------------------

DATA_PREFIX = 'apps/bezgelor_data/priv/'
NATIVE_EXT = ('.c', '.h', '.cc', '.cpp', '.rs', '.zig')


def classify_path(path, target):
    """('restart' | 'note' | 'ignore' | 'elixir', reason) for one changed path."""
    base = os.path.basename(path)
    if path == 'mix.lock':
        return 'restart', 'dependency lock changed (mix.lock): new or updated dependencies'
    if base == 'mix.exs' and (path == 'mix.exs' or re.match(r'apps/[^/]+/mix\.exs$', path)):
        return 'restart', 'project definition changed (mix.exs): applications, dependencies or compile settings'
    if path.startswith('config/'):
        return 'restart', 'configuration changed (config/): read when the node starts'
    if path in ('mise.toml', '.tool-versions'):
        return 'restart', 'Erlang or Elixir version changed'
    if path.startswith('rel/'):
        return 'restart', 'release VM settings changed (rel/)'
    if re.match(r'apps/[^/]+/priv/repo/migrations/', path):
        return 'restart', 'database migration'
    if re.match(r'apps/[^/]+/priv/repo/', path):
        return 'restart', 'database seeds or repository files (run on the restart path)'
    if path.startswith(DATA_PREFIX):
        return 'restart', 'static game data (loaded into memory once)'
    if '/c_src/' in path or '/native/' in path or path.endswith(NATIVE_EXT):
        return 'restart', 'native code (NIF or port)'
    if path.startswith(('apps/bezgelor_portal/assets/', 'apps/bezgelor_portal/priv/static/')):
        if target == 'release':
            return 'restart', 'portal assets: built and digested into the release, the digest list is read at start'
        return 'note', 'portal assets: rebuilt by the development watchers'
    m = re.match(r'apps/[^/]+/(lib|test|priv)/', path)
    if m and m.group(1) == 'lib':
        if path.endswith(('.ex', '.exs')):
            return 'elixir', None
        if path.endswith(('.erl', '.hrl')):
            return 'restart', 'Erlang source (not analysed by this check)'
        return 'note', 'template or resource compiled into its module'
    if m and m.group(1) == 'test':
        return 'ignore', 'tests'
    if m and m.group(1) == 'priv':
        return 'note', 'application file read at compile time or on use (its module is rebuilt)'
    if path.startswith(('docs/community/', 'docs/players/')):
        if path.startswith('docs/community/'):
            return 'note', ('community page rendered by the community_docs compiler into the portal priv '
                            'and read on use (no module is rebuilt or loaded, no restart)')
        return 'note', 'player help page rendered into the portal at compile time (its module is rebuilt)'
    if path.startswith('addons/'):
        return 'note', 'Field Kit add-on, read at compile time (its modules are rebuilt)'
    if path == 'tools/linux/bezgelor-linux.sh':
        return 'note', ('Linux installer served by the portal download, read at compile time '
                        '(BezgelorPortal.LinuxInstaller is rebuilt)')
    return 'ignore', 'not part of the running server'


# -- Elixir source ---------------------------------------------------------------------------------

MODULE_RE = re.compile(r'^(\s*)(defmodule|defprotocol|defimpl)\s+(.+?)\s+do\s*$')
END_RE = re.compile(r'^(\s*)end\b')
DEF_RE = re.compile(r'^(\s*)(def|defp|defmacro|defmacrop|defguard|defguardp|defdelegate)\s+([a-z_][A-Za-z0-9_?!]*)')
DOC_OPEN_RE = re.compile(r'^\s*@(moduledoc|doc|typedoc|shortdoc)\s+(~[sS])?"""')
SPEC_RE = re.compile(r'^(\s*)@(spec|type|typep|opaque|callback|macrocallback|impl)\b')
SINGLE_DOC_RE = re.compile(r'^\s*@(moduledoc|doc|typedoc|shortdoc)\b')
PROCESS_RE = re.compile(r'^\s*(use GenServer|use Agent|use GenStage|@behaviour :gen_statem|use GenStateMachine)\b'
                        r'|:gen_server\.enter_loop', re.M)
SUPERVISOR_RE = re.compile(r'^\s*(use (Supervisor|DynamicSupervisor|PartitionSupervisor)|@behaviour Supervisor)\b', re.M)
APPLICATION_RE = re.compile(r'^\s*(use Application|@behaviour Application)\b', re.M)
SCHEMA_LINE_RE = re.compile(r'^\s*(field|belongs_to|has_many|has_one|many_to_many|embeds_one|embeds_many|timestamps|'
                            r'schema|embedded_schema)\b')
STATE_VAR = r'(?:state|new_state|next_state)'
HANDLE_HEAD_RE = re.compile(r'^\s*def (handle_call|handle_cast|handle_info|handle_continue)\(')
LOCAL_CALL_RE = re.compile(r'(?<![.\w:&@])([a-z_][A-Za-z0-9_?!]*)\s*\(')
PIPE_CALL_RE = re.compile(r'\|>\s*([a-z_][A-Za-z0-9_?!]*)\b')
CAPTURE_RE = re.compile(r'&([a-z_][A-Za-z0-9_?!]*)/\d')
TABLE_ROOT_RE = re.compile(r'^(init|start|start_link|load|build|enrich|compile|index)')


class Module:
    def __init__(self, name, kind, start, indent):
        self.name, self.kind, self.start, self.indent = name, kind, start, indent
        self.end = None


class Source:
    """One version of an Elixir file: its modules, functions and which lines are code."""

    def __init__(self, text):
        self.text = text or ''
        self.lines = self.text.split('\n')
        self.modules = []
        self.defs = []  # (line, name, module, kind)
        self.doc = set()
        self._parse()

    def _parse(self):
        stack = []
        in_doc = False
        spec_indent = None
        for i, line in enumerate(self.lines, 1):
            stripped = line.strip()
            if in_doc:
                self.doc.add(i)
                if stripped.startswith('"""'):
                    in_doc = False
                continue
            if DOC_OPEN_RE.match(line):
                self.doc.add(i)
                in_doc = not stripped.endswith('"""') or stripped.count('"""') < 2
                continue
            if spec_indent is not None:
                indent = len(line) - len(line.lstrip())
                if stripped and indent > spec_indent and not DEF_RE.match(line):
                    self.doc.add(i)
                    continue
                spec_indent = None
            m = SPEC_RE.match(line)
            if m:
                self.doc.add(i)
                spec_indent = len(m.group(1))
                continue
            if not stripped or stripped.startswith('#') or SINGLE_DOC_RE.match(line):
                self.doc.add(i)
                continue
            m = MODULE_RE.match(line)
            if m:
                indent, kind, head = len(m.group(1)), m.group(2), m.group(3)
                parent = stack[-1].name if stack else None
                stack.append(Module(self._module_name(kind, head, parent), kind, i, indent))
                self.modules.append(stack[-1])
                continue
            m = END_RE.match(line)
            if m and stack and len(m.group(1)) == stack[-1].indent:
                stack.pop().end = i
                continue
            m = DEF_RE.match(line)
            if m and stack:
                self.defs.append((i, m.group(3), stack[-1].name, m.group(2)))
        for mod in stack:
            mod.end = len(self.lines)

    @staticmethod
    def _module_name(kind, head, parent):
        if kind == 'defimpl':
            m = re.match(r'([\w.]+)\s*(?:,\s*for:\s*([\w.]+))?', head)
            proto, target = m.group(1), m.group(2) or parent or 'Unknown'
            return '%s.%s' % (proto, target)
        name = head.split(',')[0].strip()
        return '%s.%s' % (parent, name) if parent else name

    def module_at(self, line):
        best = None
        for mod in self.modules:
            if mod.start <= line <= (mod.end or line) and (best is None or mod.start > best.start):
                best = mod
        return best

    def module(self, name):
        return next((m for m in self.modules if m.name == name), None)

    def body(self, mod):
        """The module's own lines (nested modules included), as text."""
        return '\n'.join(self.lines[mod.start - 1:mod.end])

    def function_at(self, line, mod):
        """The function (name) of `mod` whose body holds `line`, or None for the module body."""
        name = None
        for d_line, d_name, d_mod, _ in self.defs:
            if d_mod != mod.name or d_line > line:
                continue
            name = d_name
        return name

    def functions(self, mod):
        """{name: body text} of the module's own functions (clauses joined)."""
        own = [(line, name) for line, name, m, _ in self.defs if m == mod.name]
        bodies = {}
        for idx, (line, name) in enumerate(own):
            stop = own[idx + 1][0] - 1 if idx + 1 < len(own) else mod.end
            for nested in self.modules:
                if nested is not mod and line < nested.start <= stop:
                    stop = nested.start - 1
            bodies[name] = bodies.get(name, '') + '\n'.join(self.lines[line - 1:stop]) + '\n'
        return bodies

    def struct_lines(self, mod):
        """Line numbers of the module's own `defstruct` and `@enforce_keys` statements."""
        out = set()
        i = mod.start
        while i <= mod.end:
            line = self.lines[i - 1]
            if re.match(r'^\s*(defstruct|@enforce_keys)\b', line) and self.module_at(i) is mod:
                depth, j = 0, i
                while j <= mod.end:
                    text = self.lines[j - 1]
                    depth += text.count('[') + text.count('(') + text.count('{')
                    depth -= text.count(']') + text.count(')') + text.count('}')
                    out.add(j)
                    if depth <= 0:
                        break
                    j += 1
                i = j
            i += 1
        return out

    def struct_fields(self, mod):
        text = '\n'.join(self.lines[n - 1] for n in sorted(self.struct_lines(mod)))
        return set(re.findall(r'(?<![\w:]):([a-z_]\w*)', text)) | set(re.findall(r'\b([a-z_]\w*):\s', text))


def state_keys(text):
    """Keys a process module reads or writes on its state (`state.key`, `%{state | key: ...}`, ...)."""
    keys = set(re.findall(r'\b%s\.([a-z_]\w*)\b(?!\s*\()' % STATE_VAR, text))
    keys |= set(re.findall(r'\b%s\[:([a-z_]\w*)\]' % STATE_VAR, text))
    keys |= set(re.findall(r'Map\.(?:get|fetch!?|put|put_new|update!?|has_key\?|delete|pop|replace!?)\(\s*%s\s*,\s*:([a-z_]\w*)'
                           % STATE_VAR, text))
    for m in re.finditer(r'%%(?:__MODULE__|[A-Z][\w.]*)?\{\s*%s\s*\|' % STATE_VAR, text):
        keys |= top_level_keys(text[m.end():m.end() + 2000])
    for m in re.finditer(r'%%(?:__MODULE__|[A-Z][\w.]*)?\{([^{}]*)\}\s*=\s*%s\b' % STATE_VAR, text):
        keys |= set(re.findall(r'\b([a-z_]\w*):\s', m.group(1)))
    for m in re.finditer(r'\b%s\s*=\s*%%(?:__MODULE__|[A-Z][\w.]*)?\{([^{}]*)\}' % STATE_VAR, text):
        keys |= set(re.findall(r'\b([a-z_]\w*):\s', m.group(1)))
    return keys


def reads_term_without_default(text):
    """Does the text call :persistent_term.get/1 (a key that must exist: filled at start)?"""
    for m in re.finditer(r':persistent_term\.get\(', text):
        depth, commas, i = 1, 0, m.end()
        while i < len(text) and depth > 0:
            c = text[i]
            if c in '{[(':
                depth += 1
            elif c in '}])':
                depth -= 1
            elif c == ',' and depth == 1:
                commas += 1
            i += 1
        if commas == 0 and text[m.end():i - 1].strip():
            return True
    return False


def top_level_keys(segment):
    """The `key:` names at depth 0 of a map update's body, up to its closing brace."""
    keys, depth, i = set(), 0, 0
    while i < len(segment):
        c = segment[i]
        if c in '{[(':
            depth += 1
        elif c in '}])':
            depth -= 1
            if depth < 0:
                break
        elif c == '"':
            j = segment.find('"', i + 1)
            i = j if j > 0 else len(segment)
        elif depth == 0:
            m = re.match(r'(?<![\w:])([a-z_]\w*):\s', segment[i:])
            if m and (i == 0 or not (segment[i - 1].isalnum() or segment[i - 1] in '_:')):
                keys.add(m.group(1))
                i += len(m.group(1))
        i += 1
    return keys


def handle_heads(src, mod):
    heads = set()
    for line, _name, m, _kind in src.defs:
        text = src.lines[line - 1]
        if m == mod.name and HANDLE_HEAD_RE.match(text):
            heads.add(re.sub(r'\s+', ' ', re.split(r'\s+do\b|,\s*do:', text)[0].strip()))
    return heads


def reachable(src, mod, roots):
    """Names of the module's functions reachable by local calls from the functions in `roots`."""
    bodies = src.functions(mod)
    names = set(bodies)
    graph = {}
    for name, body in bodies.items():
        calls = set(LOCAL_CALL_RE.findall(body)) | set(PIPE_CALL_RE.findall(body)) | set(CAPTURE_RE.findall(body))
        graph[name] = (calls & names) - {name}
    seen = set()
    todo = [n for n in names if n in roots or any(TABLE_ROOT_RE.match(n) and r == '*table*' for r in roots)]
    while todo:
        n = todo.pop()
        if n in seen:
            continue
        seen.add(n)
        todo.extend(graph.get(n, ()))
    return seen


# -- git -------------------------------------------------------------------------------------------

class GitError(Exception):
    pass


def git(repo, *args):
    p = subprocess.run(['git', '-C', repo] + list(args), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if p.returncode != 0:
        raise GitError(p.stderr.decode('utf-8', 'replace').strip() or 'git %s failed' % ' '.join(args))
    return p.stdout.decode('utf-8', 'replace')


def show(repo, rev, path):
    try:
        return git(repo, 'show', '%s:%s' % (rev, path))
    except GitError:
        return None


def changed_files(repo, old, new):
    out = []
    for line in git(repo, 'diff', '--name-status', '-M', old, new).splitlines():
        parts = line.split('\t')
        status = parts[0][0]
        if status == 'R':
            out.append((status, parts[2], parts[1]))
        else:
            out.append((status, parts[1], parts[1]))
    return out


def hunks(repo, old, new, old_path, path):
    """(removed old line numbers, added new line numbers) of one file."""
    removed, added = set(), set()
    args = ['diff', '-U0', '--no-color', '-M', old, new, '--', old_path] + ([path] if path != old_path else [])
    for line in git(repo, *args).splitlines():
        m = re.match(r'@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@', line)
        if m:
            a, b = int(m.group(1)), int(m.group(2) if m.group(2) is not None else 1)
            c, d = int(m.group(3)), int(m.group(4) if m.group(4) is not None else 1)
            removed.update(range(a, a + b))
            added.update(range(c, c + d))
    return removed, added


# -- the check -------------------------------------------------------------------------------------

class Result:
    def __init__(self):
        self.reasons = []  # (path, reason)
        self.modules = set()
        self.review = []
        self.notes = []
        self.ignored = []

    @property
    def verdict(self):
        return RESTART if self.reasons else HOT

    def restart(self, path, reason):
        if (path, reason) not in self.reasons:
            self.reasons.append((path, reason))

    def as_dict(self):
        return {
            'verdict': self.verdict,
            'reasons': [{'path': p, 'reason': r} for p, r in self.reasons],
            'modules': sorted(self.modules),
            'review': self.review,
            'notes': [{'path': p, 'note': n} for p, n in self.notes],
            'ignored': [{'path': p, 'why': w} for p, w in self.ignored],
        }


class Checker:
    def __init__(self, repo, old, new, target='dev'):
        self.repo, self.old, self.new, self.target = repo, old, new, target
        self._process_structs = None

    def run(self):
        for rev in (self.old, self.new):
            git(self.repo, 'rev-parse', '--verify', '--quiet', '%s^{commit}' % rev)
        result = Result()
        for status, path, old_path in changed_files(self.repo, self.old, self.new):
            kind, reason = classify_path(path, self.target)
            if kind == 'restart':
                if path.startswith(DATA_PREFIX):
                    reason = self.data_reason(path, reason)
                result.restart(path, reason)
            elif kind == 'note':
                result.notes.append((path, reason))
            elif kind == 'ignore':
                result.ignored.append((path, reason))
            else:
                self.elixir(result, status, path, old_path)
        return result

    def data_reason(self, path, reason):
        """Who loads the data file: BezgelorData.Store at start, or a module on first use."""
        base = os.path.basename(path)
        try:
            users = git(self.repo, 'grep', '-l', '-F', base, self.new, '--', 'apps/*/lib/*').splitlines()
        except GitError:
            users = []
        users = sorted({u.split(':', 1)[1] for u in users if ':' in u})
        if not users:
            return reason
        store = [u for u in users if u.endswith('bezgelor_data/store.ex')]
        others = [module_name_of(u) for u in users if u not in store]
        parts = []
        if store:
            parts.append('into ETS by BezgelorData.Store at start')
        if others:
            parts.append('kept in memory by %s (read at start or on first use)' % ', '.join(others))
        return '%s: %s' % (reason, '; '.join(parts))

    def elixir(self, result, status, path, old_path):
        old_src = Source(show(self.repo, self.old, old_path) if status != 'A' else '')
        new_src = Source(show(self.repo, self.new, path) if status != 'D' else '')
        removed, added = hunks(self.repo, self.old, self.new, old_path, path)
        removed = {n for n in removed if n not in old_src.doc and n <= len(old_src.lines)}
        added = {n for n in added if n not in new_src.doc and n <= len(new_src.lines)}
        if not removed and not added:
            result.notes.append((path, 'comments, documentation or typespecs only: no module changes'))
            return

        base = os.path.basename(path)
        file_text = new_src.text or old_src.text
        if base == 'application.ex' or APPLICATION_RE.search(file_text):
            result.restart(path, 'application module (supervision tree) changed')
        elif 'supervisor' in base or SUPERVISOR_RE.search(file_text):
            result.restart(path, 'supervisor module (supervision tree) changed')

        # Lines per module, on each side.
        touched = {}
        for side, src, lines in (('old', old_src, removed), ('new', new_src, added)):
            for n in lines:
                mod = src.module_at(n)
                if mod:
                    touched.setdefault(mod.name, {'old': set(), 'new': set()})[side].add(n)
        for name in sorted(touched):
            self.module(result, path, name, old_src, new_src, touched[name])

    def module(self, result, path, name, old_src, new_src, lines):
        old_mod, new_mod = old_src.module(name), new_src.module(name)
        mod = new_mod or old_mod
        result.modules.add(name)
        old_body = old_src.body(old_mod) if old_mod else ''
        new_body = new_src.body(new_mod) if new_mod else ''
        changed_text = '\n'.join([old_src.lines[n - 1] for n in lines['old']] +
                                 [new_src.lines[n - 1] for n in lines['new']])

        if mod.kind == 'defprotocol':
            result.restart(path, 'protocol %s changed' % name)
        if (mod.kind == 'defimpl' and (old_mod is None or new_mod is None)) or re.search(r'^\s*@derive\b', changed_text, re.M):
            if self.target == 'release':
                result.restart(path, 'protocol implementation added or removed (%s): the consolidated protocols are fixed in a release' % name)
            else:
                result.notes.append((path, 'protocol implementation added or removed (%s): consolidated again by mix compile' % name))
        if re.search(r'@on_load|load_nif|Port\.open|open_port', changed_text):
            result.restart(path, 'native code or ports (%s)' % name)

        # Struct shape.
        struct_changed = any(n in old_src.struct_lines(old_mod) for n in lines['old']) if old_mod else False
        struct_changed = struct_changed or (any(n in new_src.struct_lines(new_mod) for n in lines['new']) if new_mod else False)
        if struct_changed and old_mod and new_mod:
            holder = self.held_by_process(name) if '/packets/' in path else None
            if '/packets/' not in path:
                result.restart(path, 'struct definition changed (defstruct of %s): values held by running processes keep the old fields' % name)
            elif holder:
                result.restart(path, 'packet struct %s changed and is kept in the state of %s' % (name, holder))
            else:
                result.notes.append((path, 'packet struct %s changed (built per message; no process keeps it in its struct)' % name))
        if re.search(r'use Ecto\.Schema|use BezgelorDb\.Schema', new_body or old_body) and \
                any(SCHEMA_LINE_RE.match(line) for line in changed_text.split('\n')):
            result.restart(path, 'Ecto schema fields changed (%s): the struct shape changes' % name)

        is_process = bool(PROCESS_RE.search(new_body or old_body))
        funcs = set()
        for side, src, m in (('old', old_src, old_mod), ('new', new_src, new_mod)):
            if m:
                funcs |= {src.function_at(n, m) or '(module body)' for n in lines[side]}

        # Tables filled at start.
        eager_term = reads_term_without_default(new_body or old_body)
        fills_table = re.search(r':ets\.new\(', new_body or old_body) or eager_term
        if fills_table and not is_process:
            roots = reachable(new_src, new_mod, {'*table*'}) if new_mod else set()
            roots |= reachable(old_src, old_mod, {'*table*'}) if old_mod else set()
            hit = sorted(f for f in funcs if f in roots)
            if hit:
                result.restart(path, 'changes how %s fills a table at start (%s)' % (name, ', '.join(hit)))
        if eager_term:
            result.restart(path, '%s keeps a cache filled at start (:persistent_term.get/1)' % name)
        elif re.search(r':persistent_term\.put\(', new_body or old_body):
            result.notes.append((path, '%s caches in :persistent_term; the cache is cleared when the module is loaded' % name))
        if re.search(r':telemetry\.attach(_many)?\([^)]*&[a-z_]\w*/\d', new_body):
            result.restart(path, '%s attaches a telemetry handler as a local function (broken by the next load)' % name)

        if is_process and old_mod and new_mod:
            self.process(result, path, name, old_src, new_src, old_mod, new_mod, lines, funcs, changed_text)
        elif is_process and old_mod is None:
            result.notes.append((path, 'new process module %s: started only by code loaded with it' % name))
        elif is_process and new_mod is None:
            result.restart(path, 'process module %s removed' % name)
        elif new_mod is None:
            result.notes.append((path, 'module %s removed: it stays loaded until the next restart' % name))

    def process(self, result, path, name, old_src, new_src, old_mod, new_mod, lines, funcs, changed_text):
        before = len(result.reasons)
        if re.search(r'^\s*use (GenServer|Agent|GenStage)\b', changed_text, re.M):
            result.restart(path, 'process options of %s changed (use GenServer ...: child spec)' % name)
        roots = {'init', 'start_link', 'callback_mode'}
        init_reach = reachable(new_src, new_mod, roots) | reachable(old_src, old_mod, roots)
        hit = sorted(f for f in funcs if f in init_reach)
        if hit:
            result.restart(path, 'changes the initial state of %s (init/1 and what it calls: %s)' % (name, ', '.join(hit)))
        known = state_keys(old_src.body(old_mod)) | old_src.struct_fields(old_mod)
        new_keys = sorted(state_keys(new_src.body(new_mod)) - known)
        if new_keys:
            result.restart(path, 'new process-state keys in %s (%s): processes started by the old code do not have them'
                           % (name, ', '.join(new_keys)))
        gone = sorted(handle_heads(old_src, old_mod) - handle_heads(new_src, new_mod))
        if gone:
            result.restart(path, 'message clauses of %s removed or changed: %s' % (name, '; '.join(gone)))
        if len(result.reasons) == before:
            result.review.append('%s is a process module; changed: %s (no new state keys; init, struct and message '
                                 'clauses unchanged)' % (name, ', '.join(sorted(funcs))))

    def held_by_process(self, packet_module):
        """The process module whose defstruct names `packet_module`, or None."""
        short = packet_module.split('.')[-1]
        for proc, text in self.process_structs():
            if re.search(r'\b%s\b' % re.escape(short), text):
                return proc
        return None

    def process_structs(self):
        if self._process_structs is None:
            self._process_structs = []
            try:
                files = git(self.repo, 'grep', '-l', '-E', 'use GenServer|enter_loop', self.new, '--', 'apps/*/lib/*').splitlines()
            except GitError:
                files = []
            for entry in files:
                path = entry.split(':', 1)[1]
                src = Source(show(self.repo, self.new, path))
                for mod in src.modules:
                    text = '\n'.join(src.lines[n - 1] for n in sorted(src.struct_lines(mod)))
                    if text:
                        self._process_structs.append((mod.name, text))
        return self._process_structs


def module_name_of(path):
    """A readable name for a lib file: the first module it defines, read from the path."""
    rel = re.sub(r'^apps/[^/]+/lib/', '', path)
    rel = re.sub(r'\.exs?$', '', rel)
    return '.'.join(''.join(w.capitalize() for w in part.split('_')) for part in rel.split('/'))


def render(result, old, new):
    out = [result.verdict]
    out.append('commits: %s..%s' % (old, new))
    if result.reasons:
        out.append('reasons:')
        out += ['  - %s: %s' % (p, r) for p, r in result.reasons]
    out.append('modules: %s' % (', '.join(sorted(result.modules)) or '(none)'))
    if result.review:
        out.append('review:')
        out += ['  - %s' % r for r in result.review]
    if result.notes:
        out.append('notes:')
        out += ['  - %s: %s' % (p, n) for p, n in result.notes]
    if result.ignored:
        out.append('not part of the running server: %d file(s)' % len(result.ignored))
    return '\n'.join(out)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    ap.add_argument('old', help='the commit the server runs')
    ap.add_argument('new', help='the commit to deploy')
    ap.add_argument('--repo', default=os.getcwd(), help='the repository (default: the current directory)')
    ap.add_argument('--target', choices=('dev', 'release'), default='dev',
                    help='dev: a server run with mix phx.server; release: a mix release (default dev)')
    ap.add_argument('--json', action='store_true', help='print the result as JSON')
    args = ap.parse_args(argv)
    try:
        result = Checker(args.repo, args.old, args.new, args.target).run()
    except GitError as e:
        print('hot_check: %s' % e, file=sys.stderr)
        return 2
    if args.json:
        print(json.dumps(result.as_dict(), indent=2))
    else:
        print(render(result, args.old, args.new))
    return EXIT[result.verdict]


if __name__ == '__main__':
    sys.exit(main())
