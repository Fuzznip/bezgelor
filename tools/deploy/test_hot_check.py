"""Unit tests for hot_check.py, the classifier of a change for a running server (HOT or RESTART).

    python3 -m unittest discover -s tools/deploy -p 'test_*.py'      (from the repository root)

Most tests build a small temporary git repository with the umbrella's layout and check one rule each.
The last class runs the classifier on commits of this repository's history (the examples in
docs/deploy/hot-deploy.md) and skips when they are absent (a shallow clone, the public copy).
"""
import contextlib
import importlib.util
import io
import json
import os
import subprocess
import tempfile
import textwrap
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, '..', '..'))

_spec = importlib.util.spec_from_file_location('hot_check', os.path.join(HERE, 'hot_check.py'))
hc = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(hc)

PURE = '''\
defmodule BezgelorCore.Math do
  @moduledoc """
  Pure functions.
  """

  @doc "Twice x."
  @spec twice(number()) :: number()
  def twice(x), do: x * 2

  def half(x), do: x / 2
end
'''

COUNTER = '''\
defmodule BezgelorWorld.Counter do
  use GenServer

  def start_link(n), do: GenServer.start_link(__MODULE__, n, name: __MODULE__)

  @impl true
  def init(n), do: {:ok, setup(%{count: n, seen: []})}

  defp setup(state), do: state

  @impl true
  def handle_call(:bump, _from, state) do
    {:reply, state.count + 1, %{state | count: state.count + 1}}
  end

  def handle_call(:seen, _from, state), do: {:reply, state.seen, state}

  @impl true
  def handle_info(:tick, state), do: {:noreply, tick(state)}

  defp tick(state), do: state
end
'''

APPLICATION = '''\
defmodule BezgelorWorld.Application do
  use Application

  def start(_type, _args) do
    Supervisor.start_link([BezgelorWorld.Counter], strategy: :one_for_one)
  end
end
'''

PACKET = '''\
defmodule BezgelorProtocol.Packets.World.ServerThing do
  defstruct [:guid, :value]

  def write(packet, writer), do: {packet, writer}
end
'''

CONNECTION = '''\
defmodule BezgelorProtocol.Connection do
  use GenServer

  defstruct [:socket, :session]

  def init(_), do: {:stop, :not_used}

  def handle_info({:tcp, _s, _d}, state), do: {:noreply, state}
end
'''

STORE = '''\
defmodule BezgelorData.Store do
  use GenServer

  def init(_) do
    :ets.new(:bezgelor_data_things, [:named_table])
    load_all_data()
    {:ok, %{}}
  end

  defp load_all_data do
    load_table(:things, "things.json")
  end

  defp load_table(table, file), do: {table, file}

  def get_thing(id), do: :ets.lookup(:bezgelor_data_things, id)
end
'''

TABLES = '''\
defmodule BezgelorData.Index do
  def load do
    :ets.new(:index, [:named_table])
    fill()
  end

  defp fill, do: :ok

  def lookup(id), do: :ets.lookup(:index, id)
end
'''

LAZY = '''\
defmodule BezgelorWorld.Relations do
  def get do
    case :persistent_term.get({__MODULE__, :v}, nil) do
      nil -> v = compute(); :persistent_term.put({__MODULE__, :v}, v); v
      v -> v
    end
  end

  defp compute, do: 1
end
'''

EAGER = '''\
defmodule BezgelorData.Guesses do
  def load, do: :persistent_term.put({__MODULE__, :v}, read())
  def get, do: :persistent_term.get({__MODULE__, :v})
  defp read, do: 1
end
'''

BASE = {
    'mix.exs': 'defmodule Bezgelor.MixProject do\nend\n',
    'mix.lock': '%{}\n',
    'config/config.exs': 'import Config\n',
    'apps/bezgelor_core/lib/bezgelor_core/math.ex': PURE,
    'apps/bezgelor_world/lib/bezgelor_world/counter.ex': COUNTER,
    'apps/bezgelor_world/lib/bezgelor_world/application.ex': APPLICATION,
    'apps/bezgelor_world/lib/bezgelor_world/relations.ex': LAZY,
    'apps/bezgelor_protocol/lib/bezgelor_protocol/packets/world/server_thing.ex': PACKET,
    'apps/bezgelor_protocol/lib/bezgelor_protocol/connection.ex': CONNECTION,
    'apps/bezgelor_data/lib/bezgelor_data/store.ex': STORE,
    'apps/bezgelor_data/lib/bezgelor_data/index.ex': TABLES,
    'apps/bezgelor_data/lib/bezgelor_data/guesses.ex': EAGER,
    'apps/bezgelor_data/priv/data/things.json': '[]\n',
    'apps/bezgelor_portal/assets/css/app.css': 'body {}\n',
    'docs/design/notes.md': 'notes\n',
}


class Repo:
    def __init__(self, path):
        self.path = path
        self.git('init', '-q')
        self.git('config', 'user.email', 'test@example.com')
        self.git('config', 'user.name', 'Test')
        self.commit(BASE, 'base')

    def git(self, *args):
        return subprocess.run(['git', '-C', self.path] + list(args), check=True, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE).stdout.decode()

    def commit(self, files, message='change', delete=()):
        for rel, text in files.items():
            full = os.path.join(self.path, rel)
            os.makedirs(os.path.dirname(full), exist_ok=True)
            with open(full, 'w') as f:
                f.write(text)
        for rel in delete:
            os.remove(os.path.join(self.path, rel))
        self.git('add', '-A')
        self.git('commit', '-q', '-m', message)
        return self.git('rev-parse', 'HEAD').strip()


class ClassifierTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.repo = Repo(self.tmp.name)
        self.base = self.repo.git('rev-parse', 'HEAD').strip()

    def tearDown(self):
        self.tmp.cleanup()

    def check(self, files, target='dev', delete=()):
        """Commit `files` on top of the base (each check starts from the base again) and classify."""
        self.repo.git('checkout', '-q', '--detach', self.base)
        new = self.repo.commit(files, delete=delete)
        return hc.Checker(self.tmp.name, self.base, new, target).run()

    def edit(self, rel, old, new):
        text = BASE[rel]
        self.assertIn(old, text)
        return {rel: text.replace(old, new)}

    def assertRestart(self, result, fragment):
        self.assertEqual(result.verdict, hc.RESTART, result.as_dict())
        self.assertTrue(any(fragment in r for _, r in result.reasons), result.reasons)

    # -- logic only --

    def test_a_pure_function_change_is_hot_and_names_the_module(self):
        r = self.check(self.edit('apps/bezgelor_core/lib/bezgelor_core/math.ex', 'x / 2', 'x / 2.0'))
        self.assertEqual(r.verdict, hc.HOT)
        self.assertEqual(sorted(r.modules), ['BezgelorCore.Math'])

    def test_comments_docs_and_specs_change_no_module(self):
        r = self.check(self.edit('apps/bezgelor_core/lib/bezgelor_core/math.ex', 'Pure functions.',
                                 'Pure functions, documented.\n  More text.'))
        self.assertEqual(r.verdict, hc.HOT)
        self.assertEqual(r.modules, set())
        r2 = self.check(self.edit('apps/bezgelor_core/lib/bezgelor_core/math.ex', '@spec twice(number()) :: number()',
                                  '# The spec.\n  @spec twice(integer()) :: integer()'))
        self.assertEqual(r2.modules, set())

    def test_tests_docs_and_tools_are_not_part_of_the_server(self):
        r = self.check({'apps/bezgelor_world/test/counter_test.exs': 'x', 'docs/design/notes.md': 'more',
                        'tools/x.py': 'y', 'deploy/bin/z': 'z'})
        self.assertEqual(r.verdict, hc.HOT)
        self.assertEqual(r.modules, set())
        self.assertEqual(len(r.ignored), 4)

    def test_compile_time_resources_are_hot(self):
        r = self.check({'apps/bezgelor_world/priv/release_notes.json': '[]', 'docs/players/guide.md': 'x',
                        'addons/BezgelorFieldKit/Config.lua': '--'})
        self.assertEqual(r.verdict, hc.HOT)
        self.assertEqual(len(r.notes), 3)

    def test_the_linux_installer_is_served_by_the_portal(self):
        r = self.check({'tools/linux/bezgelor-linux.sh': '#!/usr/bin/env bash\n'})
        self.assertEqual(r.verdict, hc.HOT)
        self.assertEqual(len(r.notes), 1)
        self.assertIn('BezgelorPortal.LinuxInstaller', r.notes[0][1])
        self.assertEqual(r.ignored, [])

    def test_community_pages_are_rendered_files_and_load_no_module(self):
        r = self.check({'docs/community/why-elixir.md': 'x', 'docs/community/test-reports/r.md': 'y'})
        self.assertEqual(r.verdict, hc.HOT)
        self.assertEqual(r.modules, set())
        self.assertEqual(len(r.notes), 2)
        self.assertTrue(all('no module' in n and 'no restart' in n for _, n in r.notes))

    # -- project, configuration, database, data --

    def test_configuration_dependencies_and_versions_need_a_restart(self):
        self.assertRestart(self.check({'config/config.exs': 'import Config\nconfig :x, y: 1\n'}), 'configuration')
        self.assertRestart(self.check({'mix.lock': '%{a: 1}\n'}), 'mix.lock')
        self.assertRestart(self.check({'apps/bezgelor_world/mix.exs': 'x'}), 'mix.exs')
        self.assertRestart(self.check({'mise.toml': '[tools]\n'}), 'version')
        self.assertRestart(self.check({'rel/vm.args.eex': '+P 1\n'}), 'rel/')

    def test_migrations_and_seeds_need_a_restart(self):
        self.assertRestart(self.check({'apps/bezgelor_db/priv/repo/migrations/20261026_add.exs': 'x'}),
                           'database migration')
        self.assertRestart(self.check({'apps/bezgelor_db/priv/repo/seeds.exs': 'x'}), 'seeds')

    def test_static_data_needs_a_restart_and_names_its_loader(self):
        r = self.check({'apps/bezgelor_data/priv/data/things.json': '[{"id": 1}]\n'})
        self.assertRestart(r, 'static game data')
        self.assertRestart(r, 'BezgelorData.Store at start')

    def test_native_code_needs_a_restart(self):
        self.assertRestart(self.check({'apps/bezgelor_crypto/c_src/srp.c': 'int x;'}), 'native')

    def test_portal_assets_need_a_restart_only_in_a_release(self):
        files = {'apps/bezgelor_portal/assets/css/app.css': 'body { margin: 0 }\n'}
        self.assertRestart(self.check(files, target='release'), 'portal assets')
        self.assertEqual(self.check(files, target='dev').verdict, hc.HOT)

    # -- supervision and processes --

    def test_application_and_supervisor_modules_need_a_restart(self):
        r = self.check(self.edit('apps/bezgelor_world/lib/bezgelor_world/application.ex', 'one_for_one', 'one_for_all'))
        self.assertRestart(r, 'application module')
        r = self.check({'apps/bezgelor_world/lib/bezgelor_world/zone_supervisor.ex':
                        'defmodule BezgelorWorld.ZoneSupervisor do\n  use DynamicSupervisor\nend\n'})
        self.assertRestart(r, 'supervisor')

    def test_a_handler_body_change_in_a_genserver_is_hot_and_listed_for_review(self):
        r = self.check(self.edit('apps/bezgelor_world/lib/bezgelor_world/counter.ex',
                                 '{:reply, state.count + 1, %{state | count: state.count + 1}}',
                                 '{:reply, state.count + 2, %{state | count: state.count + 2}}'))
        self.assertEqual(r.verdict, hc.HOT, r.reasons)
        self.assertEqual(sorted(r.modules), ['BezgelorWorld.Counter'])
        self.assertEqual(len(r.review), 1)
        self.assertIn('handle_call', r.review[0])

    def test_a_new_state_key_needs_a_restart(self):
        r = self.check(self.edit('apps/bezgelor_world/lib/bezgelor_world/counter.ex',
                                 '%{state | count: state.count + 1}', '%{state | count: state.count + 1, last: :bump}'))
        self.assertRestart(r, 'new process-state keys in BezgelorWorld.Counter (last)')
        r = self.check(self.edit('apps/bezgelor_world/lib/bezgelor_world/counter.ex',
                                 '{:reply, state.seen, state}', '{:reply, state.history, state}'))
        self.assertRestart(r, '(history)')

    def test_an_init_change_or_a_helper_it_calls_needs_a_restart(self):
        r = self.check(self.edit('apps/bezgelor_world/lib/bezgelor_world/counter.ex',
                                 '%{count: n, seen: []}', '%{count: n * 2, seen: []}'))
        self.assertRestart(r, 'initial state of BezgelorWorld.Counter (init/1 and what it calls: init)')
        r = self.check(self.edit('apps/bezgelor_world/lib/bezgelor_world/counter.ex',
                                 'defp setup(state), do: state', 'defp setup(state), do: Map.put(state, :count, 0)'))
        self.assertRestart(r, 'what it calls: setup')

    def test_a_removed_message_clause_needs_a_restart_an_added_one_does_not(self):
        r = self.check(self.edit('apps/bezgelor_world/lib/bezgelor_world/counter.ex',
                                 '  def handle_call(:seen, _from, state), do: {:reply, state.seen, state}\n', ''))
        self.assertRestart(r, 'message clauses of BezgelorWorld.Counter removed or changed')
        r = self.check(self.edit('apps/bezgelor_world/lib/bezgelor_world/counter.ex',
                                 '  @impl true\n  def handle_info(:tick',
                                 '  def handle_info(:tock, state), do: {:noreply, state}\n\n  @impl true\n  def handle_info(:tick'))
        self.assertEqual(r.verdict, hc.HOT, r.reasons)

    def test_genserver_options_need_a_restart(self):
        r = self.check(self.edit('apps/bezgelor_world/lib/bezgelor_world/counter.ex', 'use GenServer',
                                 'use GenServer, restart: :temporary'))
        self.assertRestart(r, 'process options')

    def test_a_changed_struct_needs_a_restart(self):
        r = self.check(self.edit('apps/bezgelor_protocol/lib/bezgelor_protocol/connection.ex',
                                 'defstruct [:socket, :session]', 'defstruct [:socket, :session, :buffer]'))
        self.assertRestart(r, 'struct definition changed (defstruct of BezgelorProtocol.Connection)')

    def test_a_packet_struct_is_hot_unless_a_process_keeps_it(self):
        packet = self.edit('apps/bezgelor_protocol/lib/bezgelor_protocol/packets/world/server_thing.ex',
                           'defstruct [:guid, :value]', 'defstruct [:guid, :value, :flags]')
        r = self.check(packet)
        self.assertEqual(r.verdict, hc.HOT, r.reasons)
        self.assertTrue(any('built per message' in n for _, n in r.notes))
        held = dict(packet)
        held.update(self.edit('apps/bezgelor_protocol/lib/bezgelor_protocol/connection.ex',
                              'defstruct [:socket, :session]', 'defstruct [:socket, :session]\n  # last: ServerThing'))
        # A comment does not count: the struct's own text must name it.
        self.assertEqual(self.check(held).verdict, hc.HOT)
        self.repo.git('checkout', '-q', '--detach', self.base)
        self.base = self.repo.commit(self.edit('apps/bezgelor_protocol/lib/bezgelor_protocol/connection.ex',
                                               'defstruct [:socket, :session]',
                                               'defstruct [:socket, :session, last: %ServerThing{}]'))
        packet2 = {'apps/bezgelor_protocol/lib/bezgelor_protocol/packets/world/server_thing.ex':
                   PACKET.replace('defstruct [:guid, :value]', 'defstruct [:guid, :value, :more]')}
        self.assertRestart(self.check(packet2), 'kept in the state of BezgelorProtocol.Connection')

    def test_protocol_implementations_need_a_restart_only_in_a_release(self):
        impl = {'apps/bezgelor_core/lib/bezgelor_core/encoder.ex':
                'defimpl Jason.Encoder, for: BezgelorCore.Math do\n  def encode(_, _), do: "{}"\nend\n'}
        self.assertRestart(self.check(impl, target='release'), 'protocol implementation')
        self.assertEqual(self.check(impl, target='dev').verdict, hc.HOT)

    def test_boot_time_tables_and_caches(self):
        # The code that fills a table at start (from init or load) needs a restart; a reader does not.
        r = self.check(self.edit('apps/bezgelor_data/lib/bezgelor_data/store.ex',
                                 'defp load_table(table, file), do: {table, file}',
                                 'defp load_table(table, file), do: {file, table}'))
        self.assertRestart(r, 'initial state of BezgelorData.Store')
        r = self.check(self.edit('apps/bezgelor_data/lib/bezgelor_data/store.ex',
                                 'def get_thing(id), do: :ets.lookup(:bezgelor_data_things, id)',
                                 'def get_thing(id), do: :ets.lookup(:bezgelor_data_things, id) |> List.first()'))
        self.assertEqual(r.verdict, hc.HOT, r.reasons)
        r = self.check(self.edit('apps/bezgelor_data/lib/bezgelor_data/index.ex', 'defp fill, do: :ok',
                                 'defp fill, do: :done'))
        self.assertRestart(r, 'fills a table at start (fill)')
        r = self.check(self.edit('apps/bezgelor_data/lib/bezgelor_data/index.ex',
                                 'def lookup(id), do: :ets.lookup(:index, id)',
                                 'def lookup(id), do: :ets.lookup(:index, id) |> hd()'))
        self.assertEqual(r.verdict, hc.HOT, r.reasons)
        # A cache read without a default was filled at start; one read with a default is cleared on load.
        self.assertRestart(self.check(self.edit('apps/bezgelor_data/lib/bezgelor_data/guesses.ex', 'defp read, do: 1',
                                                'defp read, do: 2')), 'cache filled at start')
        r = self.check(self.edit('apps/bezgelor_world/lib/bezgelor_world/relations.ex', 'defp compute, do: 1',
                                 'defp compute, do: 2'))
        self.assertEqual(r.verdict, hc.HOT, r.reasons)
        self.assertTrue(any('cache is cleared' in n for _, n in r.notes))

    def test_removed_modules(self):
        r = self.check({}, delete=['apps/bezgelor_core/lib/bezgelor_core/math.ex'])
        self.assertEqual(r.verdict, hc.HOT)
        self.assertTrue(any('stays loaded' in n for _, n in r.notes))
        r = self.check({}, delete=['apps/bezgelor_world/lib/bezgelor_world/relations.ex',
                                   'apps/bezgelor_world/lib/bezgelor_world/counter.ex'])
        self.assertRestart(r, 'process module BezgelorWorld.Counter removed')

    # -- the command --

    def test_exit_status_and_json(self):
        hot = self.repo.commit(self.edit('apps/bezgelor_core/lib/bezgelor_core/math.ex', 'x / 2', 'x / 4'))
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(hc.main(['--repo', self.tmp.name, self.base, hot]), 0)
        self.assertTrue(out.getvalue().startswith('HOT\n'))
        self.assertIn('modules: BezgelorCore.Math', out.getvalue())

        restart = self.repo.commit({'config/config.exs': 'import Config\n# x\nconfig :a, b: 1\n'})
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(hc.main(['--repo', self.tmp.name, '--json', self.base, restart]), 3)
        data = json.loads(out.getvalue())
        self.assertEqual(data['verdict'], 'RESTART')
        self.assertEqual(data['reasons'][0]['path'], 'config/config.exs')

        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            self.assertEqual(hc.main(['--repo', self.tmp.name, 'nosuchcommit', hot]), 2)


class SourceTest(unittest.TestCase):
    def test_modules_nest_and_defimpl_is_named_by_its_target(self):
        src = hc.Source(textwrap.dedent('''\
            defmodule A.B do
              defmodule C do
                def f, do: 1
              end

              defimpl String.Chars do
                def to_string(_), do: "b"
              end

              def g, do: 2
            end
            '''))
        self.assertEqual([m.name for m in src.modules], ['A.B', 'A.B.C', 'String.Chars.A.B'])
        self.assertEqual(src.module_at(3).name, 'A.B.C')
        self.assertEqual(src.module_at(10).name, 'A.B')
        self.assertEqual(src.function_at(10, src.module('A.B')), 'g')

    def test_doc_lines(self):
        src = hc.Source('defmodule A do\n  @moduledoc """\n  Text.\n  """\n  # c\n  @doc "x"\n  @spec f(\n          integer()\n        ) :: integer()\n  def f(x), do: x\nend\n')
        self.assertEqual(src.doc, {2, 3, 4, 5, 6, 7, 8, 9, 12})

    def test_state_keys(self):
        text = textwrap.dedent('''\
            def handle_call(:x, _from, %{zone: zone, players: p} = state) do
              state = %{state | counter: state.counter + 1, nested: %{inner: 1}}
              {:reply, state[:flag], Map.put(state, :extra, 1)}
            end
            ''')
        self.assertEqual(hc.state_keys(text), {'zone', 'players', 'counter', 'nested', 'flag', 'extra'})


class HistoryTest(unittest.TestCase):
    """The classifier on commits of this repository (docs/deploy/hot-deploy.md, Examples)."""

    def run_on(self, commit, target='dev'):
        try:
            hc.git(ROOT, 'rev-parse', '--verify', '--quiet', commit + '^{commit}')
        except (hc.GitError, OSError):
            self.skipTest('commit %s is not in this checkout' % commit)
        return hc.Checker(ROOT, commit + '~1', commit, target).run()

    def test_cone_fix_is_hot(self):
        # b3095e60f: Spell.Caster passes the caster's hit radius to Telegraph.new (a pure function).
        r = self.run_on('b3095e60f')
        self.assertEqual(r.verdict, hc.HOT, r.reasons)
        self.assertEqual(sorted(r.modules), ['BezgelorWorld.Spell.Caster'])

    def test_portal_click_routing_is_hot_with_the_zone_listed_for_review(self):
        # 454958773: a step added to Zone.Instance's unit activation, reading existing state keys only.
        r = self.run_on('454958773')
        self.assertEqual(r.verdict, hc.HOT, r.reasons)
        self.assertEqual(sorted(r.modules), ['BezgelorWorld.Interaction', 'BezgelorWorld.Zone.Instance',
                                             'BezgelorWorld.Zone.PortalPads'])
        self.assertTrue(r.review and 'BezgelorWorld.Zone.Instance' in r.review[0])

    def test_data_only_commit_needs_a_restart(self):
        # 2611e35c6: guess_index.json regenerated (with its tool and page).
        r = self.run_on('2611e35c6')
        self.assertEqual(r.verdict, hc.RESTART)
        self.assertEqual([p for p, _ in r.reasons], ['apps/bezgelor_data/priv/data/guess_index.json'])
        self.assertEqual(r.modules, set())

    def test_migration_commit_needs_a_restart(self):
        # 3e4960e46: two migrations and the schema fields they add.
        r = self.run_on('3e4960e46')
        self.assertEqual(r.verdict, hc.RESTART)
        self.assertEqual(sum('database migration' in why for _, why in r.reasons), 2)
        self.assertTrue(any('Ecto schema fields' in why for _, why in r.reasons))

    def test_new_zone_state_key_needs_a_restart(self):
        # bb6aa4da9: Zone.Instance starts keeping inert_units in its state.
        r = self.run_on('bb6aa4da9')
        self.assertEqual(r.verdict, hc.RESTART)
        self.assertTrue(any('(inert_units)' in why for _, why in r.reasons), r.reasons)

    def test_caster_struct_change_needs_a_restart(self):
        # 9bb1ea8d9: a field added to Spell.Caster's struct.
        r = self.run_on('9bb1ea8d9')
        self.assertEqual(r.verdict, hc.RESTART)
        self.assertTrue(any('defstruct of BezgelorWorld.Spell.Caster' in why for _, why in r.reasons))


if __name__ == '__main__':
    unittest.main()
