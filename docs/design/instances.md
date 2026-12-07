# Server instances

One build of the server can run as several **instances**: production (tagged releases, real players) and testing
(`main`, where every account is a tester). Each instance is its own node with its own database and its own row in
the realm list. In code an instance is a **realm** (`realms` row, `realm_id`), because "instance" already means a
zone or dungeon instance.

## What makes a node an instance

Every value below is read through one module, `BezgelorCore.Realm`, so no other code holds a realm id or an
instance name of its own. A source-scan test (`BezgelorCore.RealmLiteralTest`) fails when a literal realm id 1
appears in library code.

| Setting | Configuration | Environment (releases) | Read by |
|---|---|---|---|
| Realm id | `config :bezgelor_realm, realm_id: 2` | `REALM_ID` (default 1) | `Realm.id/0`: packet identities, character list and creation, the realm list, the release seed |
| Realm name | `config :bezgelor_realm, realm_name: "Bezgelor"` | `REALM_NAME` | `Realm.name/0` |
| Instance label | `config :bezgelor_world, :instance, name: "testing"` | `INSTANCE_NAME` (a release without it is `production`) | `Realm.label/0` |
| Default roles | `config :bezgelor_world, :instance, default_roles: [:tester]` | `INSTANCE_DEFAULT_ROLES` (comma separated) | `Realm.default_roles/0`: the permission checks |

## Where the instance shows

The **label** (`INSTANCE_NAME`, lowercase: `production`, `testing`) is the instance's name. A server without one (the
development server) shows nothing extra.

| Where | What |
|---|---|
| Realm list and login | `Realm.display_name/0`: the configured name with the label after it, `Bezgelor - Testing`, unless the instance is production or the name already says it. The release seed (`bezgelor-release activate`) writes it to the instance's `realms` row; the realm server sends it at login (`ServerRealmInfo`). The realm note is a client text id, so it cannot carry the label |
| `/c help` | starts with `Server: Testing (realm 2).` |
| The Field Kit | `hello` answers `realm: {id, name, instance}` |
| The admin pages | a badge above every page: the label, the realm id and the name players see; production red, testing amber, no label grey |
| `GET /health` | `realm: {id, name, instance}` |

## Records that name their instance

Each instance keeps its own database, but some records travel: a bug report becomes a bead in the one tracker, an
audit entry may be read next to another instance's. So these carry a `realm_id` (migrations
`20261027090000_add_realm_id_to_bug_reports_and_audit_log` and `20261027090100_add_realm_scope_to_notices_and_account_roles`;
nullable, so an older build keeps working):

| Table | `realm_id` | Effect |
|---|---|---|
| `bug_reports` | this node's realm, set when a report is filed; rows from before are backfilled with it | The bead's first line says `on Testing (realm 2)` and it gets the labels `realm-2` and `instance-testing`; the reply and retest mail say `on the Testing server`; the retest queue holds this realm's fixed reports; a realm mails only its own reports' replies; the admin report page shows it |
| `admin_audit_log` | this node's realm, set on every entry; rows from before are backfilled | an entry says where the action was taken |
| `notices` | nil (every realm) or one realm | a notice for one realm shows only there (`Notices.active/1`) |
| `account_roles` | nil (every realm) or one realm (`Authorization.assign_role/4`, `realm_id:`) | an assignment for one realm counts only there |

A record without a `realm_id` reads as this node's (`BugReport.realm_id/1`).

## Testers and default roles

On the testing instance every account holds the **Tester** role without an assignment; on production nobody does
unless a Super Admin assigns it. The role holds one key, `tester.tools`, which opens the tester forms of the chat
commands and the Field Kit (quest info, list, setup and shortcuts, teleport to a quest, its next step or a creature,
level, experience, revive, die, kill the targeted creature) on the tester's own character, and premium coins for
the tester's own account (`/c store coins`, answered only off production), and nothing else. It is not a staff key: a tester
gets no admin panel and no other command. [Roles and permissions](roles-and-permissions.md#testers) has the
details.

The default roles are counted by the permission checks (`BezgelorDb.Authorization`) and never written to
`account_roles`, so switching an instance's configuration, or resetting the testing database, leaves nothing to
clean up. When `INSTANCE_DEFAULT_ROLES` is unset, the testing instance (`INSTANCE_NAME=testing`) gives everyone
Tester and every other instance gives nothing. The development switch `gm_commands_for_all` (on in development,
refused by releases) still lets every account run every command.

**Only testing and staging may give tester or staff default roles.** Default roles may grant `tester.tools` or a
staff key (`Registry.staff_keys/0`) only on an instance whose label is on an allow-list, `testing` or `staging`
(`BezgelorDb.Authorization.DefaultRoles`). Every other label counts as production: `production`, no name, and any
name nobody planned for (`prod`, `live`, a typo), so a mistake fails closed instead of making everyone a tester.
At boot, `BezgelorWorld.InstanceGuard` (next to `BezgelorWorld.GmGuard`) checks the default roles: if any of them
grants those on such an instance, the world server refuses to start and says why. A role that is not built in is
read from the database, and counts as privileged when it cannot be read. There is no escape hatch: a server meant
for testers sets `INSTANCE_NAME=testing`. A role with only account features (Player) is allowed anywhere.

The same rule holds after boot. A change to a role's name, rule or permissions (`Authorization.create_role/1`,
`update_role/2`, `set_role_permissions/2`, which the admin role pages use) is refused when the role is one of the
instance's default roles, or would become one by its new name, and the change would give it those permissions; the
refusal is logged as an error. The built-in roles are protected (only their description can be edited), so this
matters for a role made in the admin pages and named in `INSTANCE_DEFAULT_ROLES`. In development both checks only
log; in tests they are off.

The development switch `gm_commands_for_all` (`config/dev.exs`) is development only: it skips every permission check
and the audit log. In development the boot logs one warning that it is on; a release refuses to start with it
(`BezgelorWorld.GmGuard`).

## Running two instances

Each instance is a complete server (auth, realm, world, portal and API) with its **own database**: accounts,
characters, items, mail and the market are separate, and nothing earned on testing can reach production. A player
registers on each instance's website and points the client at the instance they want (`/auth <address>`, see
[Running your own](../community/self-hosting/README.md)); each instance's realm list shows its own realm, with its
label. One login for both, and switching with the client's Change Realm button, need the accounts in a shared
database: that is later work, not part of this layout.

| | Production | Testing |
|---|---|---|
| Build | tagged releases | `main` |
| `INSTANCE_NAME` | `production` (the default) | `testing` |
| `INSTANCE_DEFAULT_ROLES` | unset (nobody is a tester) | unset (everyone is a tester), or `Tester` |
| `REALM_ID` | `1` | `2` |
| `REALM_NAME` | `Bezgelor` | `Bezgelor` (shown as `Bezgelor - Testing`; `Arboria` on the live testing server) |
| `REALM_LABEL_IN_NAME` | `1` | `1`; `0` shows the bare name, with no ` - Testing` |
| `DATABASE_URL` | `.../bezgelor` | `.../bezgelor_testing` |
| `AUTH_PORT`, `REALM_PORT` | `6600`, `23115` | `6600`, `23115` on its own address (below) |
| `WORLD_PORT` | `24000` | `24001` (any free port: the realm server tells the client) |
| `PORT`, `API_PORT` (loopback) | `4000`, `4002` | `4010`, `4012` |
| `PHX_HOST` | the production site | the testing site |
| `RELEASE_NODE` | `bezgelor_production` | `bezgelor_testing` |
| `STOREFRONT_JOKES` | unset (refused here anyway) | `1`: the joke "Play to Win" store section ([designed values](designed-values.md), "Joke store") |
| `LIVE_EVENTS` | the holidays that are on, e.g. `winterfest` ([live events](live-events.md)); unset, none | the same, to try an event before its time |

The client is given only an address for the login server, so as far as we know it always uses port 6600 (not
verified against the client): two instances on one host need two IPv4 addresses (`AUTH_HOST`, `REALM_HOST`,
`WORLD_HOST` and `WORLD_PUBLIC_ADDRESS` set to each instance's own), or the testing instance runs on another host.
Each instance has its own env file and service, and its own release directory, so production keeps its tagged
release while testing follows `main`.

Different realm ids keep the packets of the two instances apart (every identity on the wire carries the realm id),
and make a record copied from one database to the other (a bug report, an audit entry) say where it came from.
