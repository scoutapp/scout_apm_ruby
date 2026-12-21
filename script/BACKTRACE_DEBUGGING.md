# Debugging missing backtraces

For when an app's traces show:

- no **BACKTRACE** button on the slow spans in the trace **Timeline**, or
- frames in the trace **Summary** that have a file and line but no method name
  (`app/models/foo.rb in  at line 39`).

## The likely cause: Ruby 3.4

Ruby 3.4 changed how backtrace frames are written:

```
Ruby 3.3:  app/models/user.rb:12:in `block in save'
Ruby 3.4:  app/models/user.rb:12:in 'block in User#save'
```

Released agents (every version up to 7.1.0) and Scout's server expect the
first form:

- The agent's `TraceConverter#backtrace_parser` raises on the new form. The
  caller rescues that to `nil`, so the span loses its whole backtrace and the
  Timeline has no BACKTRACE.
- The server reads the method name with ``/:in\s`(\w+)/``, which doesn't match
  `'`. The Summary shows the frame with no method.

Upgrading `scout_apm` alone doesn't help. An app that upgraded to Ruby 3.4 and
lost backtraces at the same time is almost certainly this.

This branch rewrites 3.4-style frames into the old form before they leave the
agent, so both parsers work on any Ruby.

## 0. Check locally first, with DevTrace

Use the `ruby34-backtraces-devtrace` branch in development:

```ruby
# Gemfile
gem 'scout_apm', git: 'https://github.com/scoutapp/scout_apm_ruby', branch: 'ruby34-backtraces-devtrace'
```

```sh
SCOUT_DEV_TRACE=true bin/rails server
```

With DevTrace on, the debug logging below switches itself on (no other
variables needed). It prints every event in the `rails server` terminal,
writes the same events to `log/scout_backtrace_debug.jsonl`, and after each
page load prints one verdict:

```
[Scout Backtrace Debug] request GET /tickets: GOOD  {"slow_layers":1,"captured":1,...}
[Scout Backtrace Debug] request GET /reports: !! BAD: Summary frames have no method name the server can read; no Timeline backtrace kept (2 spans)
[Scout Backtrace Debug] request GET /: !! NO BACKTRACES: no layer was slow enough (threshold 0.05s) or an N+1
```

DevTrace lowers the backtrace threshold to 0.05 s, so most pages that touch
the database produce one. Open a few slow pages and read the verdicts; the
events above each verdict say why. `SCOUT_BACKTRACE_DEBUG=false` turns it off,
`SCOUT_BACKTRACE_DEBUG_STDOUT=false` keeps it out of the terminal, and
`SCOUT_BACKTRACE_DEBUG_FILE=` (empty) skips the file.

Lines logged outside a request (a `Middleware/Summary` layer with `kept: 0`)
are normal: that layer only contains Rack and gem frames.

## 1. Try the branch

```ruby
# Gemfile
gem 'scout_apm', git: 'https://github.com/scoutapp/scout_apm_ruby', branch: 'ruby34-backtraces'
```

`bundle install`, deploy, and check a slow trace recorded after the deploy:
the Timeline should have BACKTRACE on slow spans, and Summary frames should
have method names.

The branch is 6.3.0 plus these changes only, so nothing else about the agent's
behaviour changes.

## 2. Debug logging

Off unless enabled. Set on the app processes:

| Variable | Effect |
|---|---|
| `SCOUT_BACKTRACE_DEBUG=true` | Log to the Scout agent log at INFO, lines starting `[Scout Backtrace Debug]` |
| `SCOUT_BACKTRACE_DEBUG_FILE=/tmp/scout_bt.jsonl` | Also append one JSON object per line to this file |
| `SCOUT_BACKTRACE_DEBUG_LIMIT=200` | Per-process cap on per-layer events (default 200). Summaries continue after it |
| `SCOUT_BACKTRACE_DEBUG_STDOUT=true` | Also print every event to standard output |

Events, in the order you'll want to read them:

1. **`environment`** (once per process).
   - `ruby_version`, `ruby34_frame_format`: is this Ruby 3.4+?
   - `agent_root`, `rails_root` and their `_realpath`s: frames must start with
     `agent_root`. A symlinked release directory (Capistrano `current`) or a
     different working directory shows up here as a mismatch with the paths in
     `first_non_gem_frames` below.
   - `app_dir_regex`, `backtrace_additional_directories`: which directories
     count as the app's code (default `lib/`, `app/`, `config/`).
2. **`decision`**: every layer slower than the backtrace threshold (0.5 s), or
   captured as an N+1. `captured` and, if not, `reason`:
   - `under_threshold`
   - `already_had_backtrace`
   - `type_never_captured`
   - `not_a_real_request` (no Controller or Job layer)
   - `ignoring_request`
3. **`summary_bt`**: what the Summary will get.
   - `kept` = 0 with frames in `first_non_gem_frames` means the frames aren't
     under `agent_root` (compare with `environment`).
   - `under_root_not_kept` lists app frames in a directory that isn't
     recognised; add it to `backtrace_additional_directories`.
   - `method_parsed_by_server` is what Scout's server will show as the method.
     All `null` means the old-format rewrite isn't happening.
4. **`span_bt`**: what the Timeline will get. `kept` = 0 means no BACKTRACE
   button; `skipped_sample` shows frames that couldn't be parsed.
5. **`summary`**: running counts every 100 captured backtraces.

## 3. Check an app without deploying

Runs in the app, against whichever `scout_apm` version its bundle has (4.x
onwards). It loads the app but doesn't serve requests or report to Scout.

```sh
cd /path/to/app
bin/rails runner "$(bundle info --path scout_apm)/script/backtrace_check.rb"   # if the app uses this branch
bin/rails runner /path/to/scout_apm_ruby/script/backtrace_check.rb             # any version, from a clone of this branch
```

It builds a frame the way this Ruby writes them, for the app's own
`ApplicationController` file, and runs it through the agent's Summary parser,
the agent's Timeline parser and the server's method regex. It prints each
result and exits `0` (GOOD), `1` (BAD, with the reason), or `125` (couldn't
run).

It checks the parsing only. A root mismatch that exists only on the deployed
servers (symlinks, a different working directory) needs the debug logging
above.

## 4. Find the commit that broke it

`git bisect` over the app's own history, from the app's repository. Keep this
branch's clone outside the app's repo, because bisect checks out other
commits:

```sh
git clone -b ruby34-backtraces https://github.com/scoutapp/scout_apm_ruby /tmp/scout_apm_ruby

cd /path/to/app
git bisect start <bad-commit, e.g. HEAD> <a commit from when backtraces worked>
git bisect run /tmp/scout_apm_ruby/script/bisect_backtraces
git bisect reset
```

At each commit it runs `bundle install` with that commit's `.ruby-version`
(through rbenv, rvm, mise, asdf or chruby, whichever is installed), runs the
check above, and puts `Gemfile.lock` back. A commit whose bundle or app won't
load is skipped (`125`), not marked bad. `BISECT_VERBOSE=1` shows the
`bundle install` output; `RAILS_ENV` defaults to `development`, which must be
able to boot (a database, if initializers need one).

The Ruby for every `.ruby-version` in the range must be installed.

To check a single commit, run `/tmp/scout_apm_ruby/script/bisect_backtraces`
with no bisect.
