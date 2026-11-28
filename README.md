# Claude Context

An [Omarchy](https://omarchy.org/) bar widget with two tabs:

- **Usage**: your Claude usage at a glance, with the credit you have left right on the bar.
- **Context**: Claude Code's `/context` for your recent sessions: how full the context window is, and what's filling it.

## Usage tab

- **Bar label**: the credit left, e.g. `$10.73`; amber within $3 of the auto-reload line, red with a ⚠ below it.
  Hover for the pace and when the next auto-reload is due. Click opens Usage, right-click opens Context.
- **Limit warning** (v1.2): from **80 %** of the 5-hour (or weekly) limit the label turns **amber** with the %,
  e.g. `5h 85% · $6.59`; at **100 %** it turns **red**: `⚠ using credits $115.67` (extra usage spent this
  month) when extra usage is on, else `⚠ limit · 2h 10m` (time to the reset). The tooltip gives both %s, the
  5-hour reset and the extra-usage spend. `claude-credit` also sends one critical desktop popup the moment a
  limit hits 100 % ("Claude 5-hour limit reached: using credits"), re-armed once it drops back.
- **Prepaid credit**: the balance, a meter with the **red zone below the auto-reload line** ($5) and a tick on it,
  how much is left before the reload, the spend pace ($/h over the last 24 h) and when the reload will hit at that pace.
- **Spend**: today, the last 24 h and 7 days, and an hourly chart of the last 24 h.
- **Monthly credit spend limit**: spent of the cap and when it resets.
- **Plan limits**: the 5-hour session and weekly meters with reset countdowns.
- **Two accounts** (v1.3): with a second Claude Code login in its own config folder (`~/.claude-<name>`, e.g. a
  `claude-dal` launcher with `CLAUDE_CONFIG_DIR=~/.claude-dal`), the tab shows a Plan limits block per account (name,
  signed-in e-mail, 5-hour and weekly meters, last check) at the top of the tab, and the bar shows both, lettered by
  each account's e-mail domain (gmail.com = G, dal.ca = D): `G 19% · D 15% · $6.59`
  (`wk 85%` when the weekly limit is the nearer one, `⚠ 2h 10m` when one is hit, `–` before it has numbers).
  The numbers come from `claude-credit --profile <name>`; the credit, spend, cap and tokens below stay the home
  account's and say so (`SPEND · GMAIL`).
- **Tokens**: today's total, prompts, sessions and models, and the last 7 days.

It reads local files only (`bin/claude-usage`), every minute and when the panel opens:

- Plan limits and tokens come from Omarchy's own Agents collector (`~/.local/state/omarchy/agents/usage/claude.json`);
  the bar warning uses `claude-credit`'s `~/.local/state/claude-credit/plan.json` instead when it is newer
  (5-hour %, weekly %, extra usage on/off and spent this month, every 2 min while Claude Code is in use).
- The credit numbers come from a companion `claude-credit` script on a 10-minute timer, which asks Anthropic's
  OAuth usage endpoint with Claude Code's own login. That endpoint has the monthly cap and what's been spent, but
  not the prepaid balance, so `claude-credit --set <balance>` (the "Available for any task" figure on claude.ai's
  Usage page) starts an estimate that subtracts spend from then on. It also pops up a desktop warning near the
  reload line and again below it. **Refresh** on the tab runs it straight away.
  Without `claude-credit` the tab shows plan limits and tokens only.

<p><img src="preview.png" alt="The Claude Context panel: session picker, model and tokens used, the 20x10 context grid, and a legend with tokens and share per category" width="340"></p>

- **The grid**: 20 x 10 cells, each 0.5% of the context window, coloured by category in `/context` order,
  then free space, then the autocompact buffer (red).
- **Legend**: every category with its tokens and share of the window. Deferred tools are listed dimmed, since
  they aren't loaded.
- **Session picker**: the newest session by default; pick any of the 8 most recent (title, folder, age).
- **Refresh**: runs when you open the Context tab, press **R**, click Refresh or right-click the icon. Esc
  closes it. **U** / **C** switch tabs.

It sits well next to Omarchy's own Agents widget.

## How the Context tab works

`bin/claude-context` runs Claude Code's own `/context` on a **throwaway fork** of the session:

```bash
claude -p --resume <session> --fork-session --no-session-persistence \
  --setting-sources user --settings '{"disableAllHooks": true}' --strict-mcp-config /context
```

That makes **no API call** (about 3 s) and the real session is never written to. The script parses the output
into JSON for the panel. It runs non-interactively, so tool sizes can differ slightly from `/context` inside
the live session. "Last API call sent N tokens" is read from the session's transcript in `~/.claude/projects`.

### What it does and doesn't run

`/context` has to run from the session's own project folder, and Claude Code's headless mode would normally
load that project's hooks and MCP servers there without asking. Opening the panel must not run anything a
repo can change after the fact, so the extra flags above turn all of that off for the inspection:

- **No project code runs.** The project's and local settings (where a repo's hooks live) and its MCP servers
  (`.mcp.json`) are not loaded, and hooks from your own user settings are skipped too.
- **The numbers can differ from the live session.** Because no MCP servers are started, the legend leaves
  out the MCP tools category, so for a session that used MCP servers the free space shown is larger than in
  the live session. Anything that came only from the project's own settings (a project-level model setting
  or project-enabled plugins, say) isn't applied either. For a session with neither, the output is the same.
- **Nothing is sent anywhere.** The plugin reads transcripts under `~/.claude/projects` locally and makes
  no network requests of its own.

## Install

```bash
omarchy plugin add https://github.com/jchisholm59/omarchy-claude-context.git --enable
```

Needs [Claude Code](https://claude.com/claude-code) and `python3` (part of a stock Omarchy install).
No sudo or pkexec is required.
The script looks for `claude` on `PATH`, then in `~/.local/bin`, `~/.claude/local` and mise's install directory,
since Omarchy's shell doesn't see a terminal's PATH.

To put it right after the Agents icon: `omarchy bar move jim.claude-context --section right`, or use
[Widget Controller](https://github.com/jchisholm59/omarchy-widget-controller).

## Remove

```bash
omarchy plugin remove jim.claude-context
```

It keeps no files of its own outside the plugin folder.

## Command line

```bash
~/.config/omarchy/plugins/jim.claude-context/bin/claude-context --list   # recent sessions, JSON
~/.config/omarchy/plugins/jim.claude-context/bin/claude-context [id]      # /context for one (default newest)
omarchy-shell jim.claude-context toggle                                   # open/close the panel
```
