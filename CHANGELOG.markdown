# Pending

- Include the model name in the metric for `delete_all` on Rails 7.0 and newer, and for raw `DELETE` queries. They were reported as `/destroy` instead of e.g. `User/destroy`

# 7.1.1

This release restores trace backtraces, and the method names in them, on Ruby 3.4 and newer.

- Keep request and job trace backtraces on Ruby 3.4 and newer. Ruby 3.4 writes backtrace frames as `'block in User#save'` instead of `` `block in save' ``, which detailed traces couldn't parse, so slow spans lost their backtrace in the trace Timeline and frames in the trace Summary showed no method name. The agent now sends trace backtrace frames in the pre-3.4 format on every Ruby (error backtraces are unchanged), keeps frames from code evaluated at line 0, which have no line number, and skips a frame it can't parse instead of dropping the whole backtrace (#663)

# 7.1.0

This release changes when the agent starts. It no longer starts threads or makes network calls while the app boots: each process starts reporting once it has booted and does work, such as its first request or job, or an app server or job framework hook. A process that is idle sends nothing until then, so where no such hook applies, a deploy shows up in Scout with the first traffic. It also adds timeouts to the reporting HTTP connection.

- Set connect, read and write timeouts on the reporting HTTP connection so a slow or unresponsive Scout host can no longer block the reporting thread for Net::HTTP's 60s default. Configurable via `connect_timeout`, `read_timeout` and `write_timeout` (each defaults to 5s; `write_timeout` requires Ruby 2.6+). A value that isn't a positive number of seconds falls back to the default. On exit, the agent now waits for its reporting thread at most about one report's timeouts (their sum plus a second), after saving its metrics, and not at all while that thread sends the startup report. It no longer interrupts a report in progress (on Ruby 3.3 that cancelled its DNS lookup), and a report cut off by the exit before its payload started going out gives up its claim on that minute, so another process on the host can still send it (#617, #618)
- Stop capturing background job errors when `errors_enabled` is false (the default). The SolidQueue, GoodJob, DelayedJob, Que, Sneakers, Shoryuken and Faktory integrations captured failed jobs into the error buffer regardless of the setting, and when errors are enabled they now also skip exceptions listed in `errors_ignored_exceptions` (by default `ActiveRecord::RecordNotFound` and `ActionController::RoutingError`) (#658)
- Fix `ScoutApm::ErrorService.capture`, which raised `NoMethodError` when errors were enabled. It now delegates to `ScoutApm::Error.capture`, so an exception that was never raised gets a backtrace instead of raising in Rails apps (#658)
- Start no agent threads and make no network calls while the app boots. Instruments are still installed at boot, but each process starts reporting on its own once the app has booted and the process does work: its first request or job, or an app server or job framework hook that runs in it (Puma's `before_worker_boot`, Unicorn, Passenger, Rainbows, Sidekiq startup, Resque `before_first_fork`, DelayedJob). A preloading master (Puma `preload_app!`, which `bin/rails server` uses on Rails 8, or Unicorn) serves nothing, so it no longer runs agent threads or reports, and Puma no longer lists agent threads in its "Detected N Thread(s) started in app boot" warning (#618)
- A process that is idle sends nothing, not even its startup report, until its first request or job, so without one of those hooks a deploy shows up in Scout when the first traffic arrives. The startup report is sent once per process tree: each worker of a preloading master that never reported sends its own, but a process forked from one that already sent it (such as a Resque job's child) doesn't. Resque with `start_resque_server_instrument: false` forks a child per job that reports on its own, so each job's child may start its own metrics thread; the Resque parent reports either way, and sends what those children save (they save only when Resque runs at_exit hooks, `RUN_AT_EXIT_HOOKS`; by default they leave with `exit!`)
- A forked child no longer reports metrics or errors that its parent had collected but not yet sent, or a request the parent had in progress. Servers that refork workers from a worker (Puma `fork_worker`, Puma 8.1's `mold_worker`, Pitchfork) are not covered yet. A preloading master that does real work before it forks (such as a warm-up request in `config.ru`, or a job run in a `before_fork` hook) starts reporting in the master, so its agent threads exist when it forks. Resque's per-job forks are not covered either: the long-lived Resque parent starts reporting from its `before_first_fork` hook, as before, so its agent threads are running while it forks each job. On Ruby 3.3 and older, a fork while one of those threads is in a DNS lookup (`getaddrinfo`) can leave the job's child hung; Ruby 3.4 and later make fork wait for DNS lookups (#618, #661)
- `Agent#start_background_worker` now starts reporting the same way as the agent's own hooks: it ignores its arguments, sends the startup report once per process tree, returns false until the app has booted, and returns true when reporting is already running, and `Agent#start_background_worker?` is kept for compatibility and always returns true (#618)
- The error service thread starts on the first captured error instead of at boot, and the async recording thread on the first request (#618)
- Failing to create a thread (`ThreadError: can't alloc thread`) no longer aborts the agent's start. The agent logs a warning and tries again a minute later, and async recording falls back to recording inline (#618)
- Report the app server as `puma` instead of `null` when Puma is started with `bin/rails server` (#618)
- The startup report no longer loads `ActiveRecord::Base` while the app's initializers are still running, which made Rails ignore ActiveRecord settings made in an initializer, such as `config.active_record.encryption` keys and `filter_parameters` (#656)

# 7.0.0

This release officially drops support for Ruby 2.1 through 2.4. The gem now requires Ruby 2.5 or newer.

- Require Ruby 2.5 or newer (`required_ruby_version >= 2.5`); Ruby 2.1–2.4 are no longer supported
- Avoid Ruby 3.4+ "literal string will be frozen" deprecation warnings in `UniqueId` and `LayawayFile` (#652)
- DevTrace now injects its trace into HTML responses that another middleware, such as Hotwire::Spark, returns as a plain Array body (#653)
- Resque: forked workers now send the parent's remote server a token it generates at startup, and a second Resque parent on the same host binds a free port if `remote_agent_port` is taken (#654)

# 6.4.0

HTTPS reporting now verifies Scout's certificates against the OS trust store by default instead of the CA file bundled with the gem. To keep using a specific CA file, set `SCOUT_SSL_CERT_FILE` (or `ssl_cert_file`) to its path.

- Use the OS trust store by default for HTTPS reporting, falling back to the bundled CA file when unavailable (#647)
- Fall back to the bundled CA file when the OS certificate directory has no certificates or `SSL_CERT_FILE`/`SSL_CERT_DIR` is set, and log which trust store HTTPS reporting uses (#649)
- Update the bundled CA file to Mozilla's current root certificates, removing roots Mozilla no longer trusts (#650)

# 6.3.3

- Encode the JSON reporting payload with the json library instead of the hand-written encoder (#641)
- Sanitize each SQL statement only once instead of on every `SqlSanitizer#to_s` call (#642)
- Remove `[[...]]` bind lists that are on their own lines from Postgres SQL (#645)

# 6.3.2

- Build the per-minute debug dumps of metrics, slow traces and auto-instrument histograms only when debug logging is enabled (#639)

# 6.3.1

- Capture route names for Grape 4 (#635)

# 6.3.0

- Fix span leak on `ActionController::Live` streaming requests (#631)

# 6.2.1

- Fix `SystemStackError` with `grape >= 3.3.0` by falling back to `prepend` instrumentation when Grape owns `Endpoint#run` itself (#624)
- Fix a GraphQL layer leak where an unhandled exception skipping `end_execute_field` could leave stale layers on the request (#626)
- Honor `SCOUT_LOG_LEVEL` during agent bootstrap instead of always logging at the default level (#628)
- Use `HEROKU_BUILD_COMMIT` for Heroku git revision detection, since `HEROKU_SLUG_COMMIT` is deprecated (#625)

# 6.2.0

- Fix compatibility with `http >= 6.0.0` (#613)

# 6.1.1

- Fix Redis 5 prepend interaction (#611)

# 6.1.0
- Ruby 4 support
- Update gem metadata
- Add `backtrace_additional_directories` config option to allow additional directories to be included in the backtrace parser

# 6.0.2
- Fix `endpoint_sample_rate` and `job_sample_rate` to support float values

# 6.0.1
- Fix capturing of job params for non ActiveJob

# 6.0.0

**Breaking Change**
Sampling configuration options now take `float` arguments between `0.0` and `1.0`. This means
you can now set sample rates lower than one. Backwards compatibility is maintained for
existing config > 1 by converting to a percentage internally. **If your endpoint is
sampled at exactly 1%, you must now set `0.01` instead of `1`.**

- Add Prism AutoInstruments Support (#582) (#594)
- Add OpenSearch instrumentation (#563)
- Add HTTPX instrumentation (#588)
- Add ability to automatically capture Sidekiq job args as context
  - `job_params_capture` - Set to true to enable job argument capturing
  - `job_params_filter`  - A list of arguments to filter (automatically includes Rails filtered_parameters)
- Fix user error context being incorrectly flattened (#581)
- Handle Delayed Job PerformableMethod jobs for error tracking (#584)
- Require 'httpclient' library on instrumentation install (#586)
- Add support for Puma 7.0 hook format (#589)
- Update sample rate to support floats (#564)
- Reintegrate Regex support for ignored URIs (#574)

# 5.8.0
- Add error monitoring to SolidQueue, faktory, goodjob, que, shoryuken, sneakers (#571)
- Treat exclusive time as total time for limited layers in background jobs (#576)
- Remove unused time util conflict with DeviseTokenAuth (#575)
- Add transaction ID to error records (#568)-
- Adds request method to captured error context (#577)
- Enable Delayed Job error tracking (#565)

# 5.7.1
- Update error capture API to use context (#560)
- Filter env in error records (#559)

# 5.7.0
- Fix native extension compilation with GCC 15 (#552)
- Handle non Rails/ActiveSupport applications w/ sampling (#557)

# 5.6.5
- Improve error capture API (#555)
- Add git sha and agent time tracking to error payloads (#554)
- Add support for named spaced jobs in sampling (#549)

# 5.6.4
- Use new ActiveJob class name and timestamp units for Sidekiq 8+ (#544)

# 5.6.2
- Fix deprecation warning for Sidekiq 7.1.5+ (#535)
- Add support for Mongoid 8 and 9. Remove support for old versions. (#538)
- Detect deployed SHA from Kamal (#528)

# 5.6.1
- Fix `job_sample_rate` and `endpoint_sample_rate` default configuration values (#529)

# 5.6.0
- New options for sampling and ignore configuration (#521)
  - `sample_rate` - Set the rate at which requests are sampled globally (1-100, a percentage of requests to keep).
  - `ignore_endpoints` - Ignore endpoints by regex matching prefix (Same as and replaces `ignore`)
  - `sample_endpoints` - Sample endpoints by regex matching prefix (i.e. ['/foo:70']).
  - `endpoint_sample_rate` - Set the rate at which all non-matching web requests are sampled.
  - `ignore_jobs` - Ignore Jobs by explicit name match.
  - `sample_jobs` - Sample Jobs by explicit name match (i.e. ['MyJob:70']).
  - `job_sample_rate` - Set the rate at which all non-matching background jobs are sampled.

# 5.5.0
- Fix undeclared logger in grape instruments (#510)
- Drop guaranteed support for Rubies <= 2.4
- Instrument Resque without relying on forking per job (#514)

# 5.4.0
* Add support for GoodJob (#506)
* Add support for Solid Queue (#508)

# 5.3.8
* Avoid inaccurate websocket queue time capturing (#494)

# 5.3.7
* Fix parser dependency issue

# 5.3.6
* Fix AutoInstruments when instrumenting hash with shorthand (#486)
* Fix Connection Handling deprecation in ActiveRecord for Rails 7.1 (#483)
* Update ActionView partial instrumentation for Rails 7 (#487)

# 5.3.5
* Fix adding instrumentation of ActiveRecord after configuration has initialized for Rails versions greater than 3. (#465)
* Fix typo with double use of PercentilePolicy, instead of PercentPolicy, for scoring. (#468)
* Fix span annotations/desc for external service requests with the use of prepend. (#471)
* Fix ActiveSupport methods and replace them with non ActiveSupport methods. (#474)

# 5.3.4
Unused.

# 5.3.3

* Fix double firing of Puma `on_worker_boot` when preloading. (#463)

# 5.3.2

* Update redis instruments to support redis v5.0+ (#458)
# 5.3.1

* Fix typo in HTTPClient prepend instrumentation (#457)

# 5.3.0

* Add configuraiton option to use `Module#prepend` instead of `Module#alias_method` (default)
  for instrumentation (#448). The default method for instrumentation has not changed, but
  configuration options were added to allow switching to `Module#prepend` for most
  instrumentation. Refer to the documentation for more information:
  [Library Instrumentation Method](https://scoutapm.com/docs/ruby/configuration#library-instrumentation-method)

# 5.2.0

* Use Sidekiq lifecycle hooks to start Scout agent on Sidekiq start. (#449)

# 5.1.1

* Improvements to SqlServer scrubbing in SqlSanitizer (#422)

# 5.1.0

* Specify correct (MIT) license in Gemspec (#430)
* Install HTTP::Client instruments (#420)
* Sanitize FROM jsonb_as_recordset AS correctly in Postgres (#332)
* Call to_h on `ActiveRecord::Base.configurations` (#434)
* Allow loading of trusted `config/scout_apm.yml` via `YAML.unsafe_load` if available (#435)
* Better exception handling when loading config (#436)
* Check for nil other_metric_set in merge_external_service_metrics (#437)
* Log `warn` in InstructionSequence only if SCOUT_LOG_LEVEL is debug (#438)
* Check for Parser::TreeRewriter before loading AutoInstruments to avoid LoadError (#440)
* Fall back to STDERR upon exception in build_logger (#441)


# 5.0.0

* Add External Service metrics reporting (#403)
* Relicense to MIT (#429)
* Opt out of frozen string literals in select files (#427)
* Fall back when logger can't write to destination (#423)
* Avoid exception on race condition (#407)
* Add Mina deploy tracking support (#327)

# 4.1.2

* Add record_queue_time configuration (PR #422)

# 4.1.1

* Fix issue with Typheous Hydra instrument (#418)

# 4.1.0

* Preload Celluloid in Shoryuken instrumentation (#331)
* Fix deprecation warning in Rails 6.1+ (#365)
* Set Typheous's desc more directly (#392)
* Delegate to ActiveRecord #log more intelligently (#394)
* Don't delay starting agent when possible (#397)
* Fix template naming issue in Rails 6+ (#399)
* Avoid double-counting issue with AutoInstruments (#405)
* Renaming test files for Remote::{Server|Route|Message} to be included in test run (#409)
* More robust naming of Sidekiq jobs (#412)
* Allow render_template instruments to work with older Rails (#413)
* Fix function to manually capture exceptions (#415)
* Enhance SQL Sanitization (#417)

# 4.0.4

* Add Faktory Support (#385)
* Remove Regexp hack for 1.8.7 (no longer supported) (#384)
* More robust DelayedJob detection (#382)
* Fix kwargs handling in Tracing module (#381)

# 4.0.3

* Handle edge case with nil Typhoeus current-layer (#380)
* Fix args passing to render_partial (#379)

# 4.0.2

* Add Typhoeus instrumentation (#376)

# 4.0.1

* Add support for Ruby 3.0 (#374)
* Use Github Actions for CI (#370)
* Fix edge case in sanitization of Postgres SQL (#368)

# 4.0.0

* Require Ruby >= 2.1 (#270)
* ErrorService reporting. Enable with `errors_enabled` config setting. (#347)
* Modular SlowRequestPolicy (#364)
* Fix deprecation warnings (#354)

# 2.6.10

* Fix an edge case in JSON serialization (#360)

# 2.6.9

* Add `ssl_cert_file` config option (#352)
* Improve sanitization of Postgres UPDATE SQL (#351)
* Allow custom URL sanitization (#341)

# 2.6.8

* Lock rake version for 1.8.7 to older version (#329)
* Delete unneeded .DS_Store file that snuck in (#334)
* Fix typo in "queue_time_ms"
* Fix Rails 6 deprecation warning at boot time (#337)
* Fix partial naming on Rails 6.0 (#339)
* Support Sidekiq 6.1 instrumentation (#340)

# 2.6.7

* Remove accidental call to `as_json`

# 2.6.6

* Add basic support for parsing Microsoft SQLServer queries (#317)
* Refine Postgresql Sanitization with subqueries and JSON operations (#262)

# 2.6.5

* Add a tag to any requests that reach maximum number of spans (#316)
* Update testing library Mocha (#315)
* Fix case sensitivity mismatch in Job renaming (#314)
* Add support for Sneakers 2.5 (#313)
* Fix edge case with Resque instrumentation (#312)
* Fix missing source code when used with BugSnag (#308)

# 2.6.4

* Add defensive check against a nil @address in Net/HTTP instruments (#306)

# 2.6.3

* Standardize Metadata with other language agents (#302)
* Add Mongoid 7.x support (#295)
* Add HTTP::Client support (#260)

# 2.6.2

* Fix Autoinstruments logging when running without ActiveSupport (#290)
* Fix edge-case Autoinstruments syntax error (#287)
* Fix invalid syntax for running on Ruby 1.8.7

# 2.6.1

* Logging total autoinstrumented spans and the ratio of significant to total spans (#283).
* Added `autoinstruments_ignore` option (also #283).

# 2.6.0

* Autoinstruments (#247). Disabled by default. Set `auto_instruments: true` to enable.

# 2.5.3

* Add Que support (#265)
* Add Memcached support (#279)

# 2.5.2

* Don't process limited layers in detailed traces (#268)
* Fix OctoShark (and other gems which patch ActiveRecord) interaction (#217)
* Legacy [Rails 2.3 fix for as_json](https://github.com/scoutapp/scout_apm_ruby/pull/276)

# 2.5.1

* Decrease timeline trace span limit to 1,500 to address [this bug](https://github.com/scoutapp/scout_apm_ruby/issues/267).

# 2.5.0

* Added timeline traces and an associated `timeline_traces: true` config option.
* Increased timeline traces span limit to 2,500 from 500.

# 2.4.24

* Fix for prepending view instruments in the case of templates that lack a `virtual_path` (#257).

# 2.4.23

* Extend #251 to use prepend on all view instruments (#255)

# 2.4.22

* Support Rails 6.0 View Instruments (#251)
* Update documentation URLs (#236)

# 2.4.21

* App & Background Integrations only install when needed (#228)
* New Setting `collect_remote_ip`, to optionally disable automated capture of
  end-user IP Address. No change to default behavior.
* Allow setting `compress_payload` option from ENV var (#234)

# 2.4.20

* `start_resque_server_instrument` option to allow disabling the WEBrick server
   component in custom installation scenarios
* Allow setting `revision_sha` setting in YAML

# 2.4.19

* Fix disabled_instruments (#220)

# 2.4.18

* Add Shoryuken Support (#215)
* Add Sneakers Support (#216)

# 2.4.17

* Renames SQL `BEGIN` and `COMMIT` statements from `SQL#other` to `SQL#begin` and `SQL#commit`, respectively.
* Makes naming between transaction and database metrics consistent. Previously, database metrics lacking a provided ActiveRecord label were named `SQL#other`.

# 2.4.16

* Fix synchronization bug in Store (#205, PR #210)

# 2.4.15

* Fix bug that causes no data to be reported to Scout when DataDog is installed (#211)
* Fix `NoMethodError for LayerChildrenSet` when `log_level: debug` in certain situations.

# 2.4.14

* Fix database connection issue when installed in an app also using the Textacular gem

# 2.4.13

* Incorporating total time consumed into transaction trace policy

# 2.4.12

* Calculates DelayedJob queue latency correctly when jobs are scheduled to run in the future

# 2.4.11

* Adds transaction + periodic reporting callback extension support
* Use Module#prepend if available for ActiveRecord `exec_query` instrument

# 2.4.10

* Improve ActiveRecord instrumentation across Rails 3.2+, and adding support
  for the newly released Rails 5.2

# 2.4.9

* ScoutApm::Transaction#rename and #ignore API
* Explicit custom instrumentation with ScoutApm::Tracer#instrument blocks,
  without needing to include a module
* Quieter logging in normal startup cases
* Upgraded testing infrastructure

# 2.4.8

* Fix issue with detailed middleware instrumentation

# 2.4.7

* Fix issue recording backtraces

# 2.4.6

* Fix an edge case for Resque instrumentation

# 2.4.5

* More robust installation of instruments at startup
* Several (very) minor bug fixes

# 2.4.4

* Prevent agent from starting when monitor=false
* Fix double-counting of HTTP requests when multiple http libraries are present
* Fix an issue with Resque instrumentation

# 2.4.3

* Ensure a startup hook runs on forking webservers

# 2.4.2

* Fix shutdown hook for Passenger

# 2.4.1

* Fix logging on STDOUT only platforms (Heroku)

# 2.4.0

* Rework agent startup sequence
* Install all background job instrumentations if you're running more than one
* Capture longer individual SQL statements
* Capture multiple SQL statements if multiple are run during a single AR call.

# 2.3.5

* More robust recovery from stale layaway files
* Quiet logging when hitting unusual layaway file limits
* Better naming for Sidekiq delayed method jobs
* Webrick is only required if actually needed

# 2.3.4

* Capture 300 characters of a url from net/http and httpclient instruments (up from 100).

# 2.3.3

* Capture ActiveRecord calls that generate more complex queries
* More aggressively determine names of complex queries (to determine "User/find", "Account/create" and similar)
* Increases the maximum size of SQL queries that are sanitized to 16KB from 4 KB
* Captures all SQL individual queries generated in a given AR call (previous only a single query was captured)

# 2.3.2

* More robust startup sequence when using `rails server` vs. directly launching an app server
* Avoid incompatibility with 3rd party gems that aggressively obtain database connections

# 2.3.1

* Fix DevTrace bug

# 2.3.0

Note: ScoutApm Agent version 2.2.0 was the initial ScoutProf agent that was
determined quickly to be a big enough change to warrant the move to 3.0. We are not
reusing that version number to avoid confusion.

* Deeper database query instrumentation. The agent now collects app-wide
  database usage on every call. This will allow you to better identify
  persistently slow queries, and capacity bottlenecks.
* Optimize the approach used during recording each request to avoid unnecessary
  work, improving performance

# 2.1.32

* Better naming when using Resque + ActiveJob
* Better naming when using Sidekiq + DelayedExtension

# 2.1.31

* Better detection of Resque queue names
* Fix passing arguments through Active Record instrumentation. (Thanks to Nick Quaranto for providing the fix)
* Stricter checks to prevent agent from starting in Rails console

# 2.1.30

* Add Resque support.

# 2.1.29

* Add `scm_subdirectory` option. Useful for when your app code does not live in your SCM root directory.

# 2.1.28

* Changes to app server load data

# 2.1.27

* Don't attempt to call `current_layer.type` on nil

# 2.1.26

* Bug fix [4b188d6](https://github.com/scoutapp/scout_apm_ruby/commit/4b188d698852c86b86d8768ea5b37d706ce544fe)

# 2.1.25

* Automatically instrument API and Metal controllers.

# 2.1.24

* Capture additional layers of application backtrace frames. (From 3 -> 8)

# 2.1.23

* Extend Mongoid instrumentation to 6.x

# 2.1.22

* Add DevTrace support for newest 4.2.x and 5.x versions of Rails

# 2.1.21

* Fix edge case, causing DevTrace to fail
* Add debug tooling, allowing custom functions to be inserted into the agent at
  key points.

# 2.1.20

* Add a `detailed_middleware` boolean configuration option to capture
  per-middleware data, as opposed to the default of aggregating all middleware
  together.  This has a small amount of additional overhead, approximately
  10-15ms per request.

# 2.1.19

* Log all configuration settings at start when log level is debug
* Tune DelayedJob class name detection

# 2.1.18

* Max layaway file threshold limit

# 2.1.17

* Additional logging around file system usage

# 2.1.16

* Extract the name correctly for DelayedJob workers run via ActiveJob

# 2.1.15

* Limit memory usage for very long running requests.

# 2.1.14

* Add TrackedRequest#ignore_request! to entirely ignore and stop capturing a
  certain request. Use in your code by calling:
    ScoutApm::RequestManager.lookup.ignore_request!

# 2.1.13

* Rework Delayed Job instrumentation to not interfere with other instruments.

# 2.1.12

* Revert 2.1.11's Delayed Job change - caused issues in a handful of environments

# 2.1.11

* Support alternate methods of launching Delayed Job

# 2.1.10

* Fix issue getting a default Application Name when it wasn't explicitly set

# 2.1.9

* Send raw histograms of response time, enabling more accurate 95th %iles
* Raw histograms are used in Apdex calculations
* Gzip payloads
* Fix Mongoid (5.0) + Mongo (2.1) support
* Initial Delayed Job support
* Limit max metric size of a trace to 500.


# 2.1.8

* Adds Git revision detection, which is reported on app load and associated with transaction traces

# 2.1.7

* Fix allocations extension compilation on Ruby 1.8.7

# 2.1.6

* Support older versions of Grape (0.10 onward)
* Vendor rusage library
* Fix double-exit that caused error messages when running under Passenger

# 2.1.5

* Be less strict loading Rails environments that don't have a matching
  scout_apm.yml section. Previously we raised, now we log and continue
  to load with the ENV settings
* Fix a memory leak in error recovery code
* Fix a minor race condition in data coordination between processes.
  * There was a tiny sliver of a window where a lock wasn't held, and it caused
    an exception to be raised.

# 2.1.4

* Enhance regular expression that determines if a backtrace line is "inside"
  the application
    * Avoids labeling vendor/ as part of the monitored app

# 2.1.3

* Less noisy output on errors with Context
  * Not logging errors w/nil keys or values
  * Bumping log level down from WARN => INFO on errors
* Fix error with complicated AR queries
  * Caused high log noise
* Sidekiq instrumentation changes to handle a variety of edge cases

# 2.1.2

* Applies `Rails.application.config.filter_parameters` settings to reported transaction trace uris
* Fix incompatibility with ResqueWeb and middleware instrumentation

# 2.1.1

* Fix an issue with AR instrumentation and complex queries
* Fix use of configuration option `data_file`
* Update unit tests

# 2.1.0

* Added ignore key to configuration to entirely ignore an endpoint. No traces
  or metrics will be collected. Useful for health-check endpoints.
* Better logging for DevTrace

# 2.0.0

* Reporting object allocation & mem delta metrics and mem delta for requests and jobs.
* Collecting additional fields for transactions:
  * hostname
  * seconds_since_startup (larger memory increases and other other odd behavior more common when close to startup)
* Remove unused & old references to Stackprof
* Fixing exception on load if no config file is provided
* DevTrace BETA

# 1.6.8

* Don't wait on a sleeping thread during shutdown

# 1.6.7

* Mongoid bugfixes

# 1.6.6

* Bugfix related to DB detection

# 1.6.5

* Add Mongoid 5.x support
* Fix autodetection of mysql databases

# 1.6.4

* Add Grape instrumentation
* Handle DATABASE_URL configurations better
* Change default (undeteced) database to Postgres (was Mysql)

# 1.6.3

* Handle nil ignore_traces when ignoring trace patterns

# 1.6.2

* Use a more flexible approach to storing "Layaway Files" (the temporary data
  files the agent uses).

# 1.6.1

* Remove old & unused references to Stackprof. Prevent interaction with intentional usage of Stackprof

# 1.6.0

* Dynamic algorithm for selecting when to collect traces. Now, we will collect a
  more complete cross-section of your application's performance, dynamically
  tuned as your application runs.
* Record and report 95th percentiles for each action
* A variety of bug fixes

# 1.5.5

* Handle backslash escaped quotes inside mysql strings.

# 1.5.4

* Fix issue where error counts were being misreported
* Politely ignore cases when `request.remote_ip` raises exceptions.

# 1.5.3

* Fix another minor bug related to iso8601 timestamps

# 1.5.2

* Force timestamps to be iso8601 format

# 1.5.1

* Add `ignore_traces` config option to ignore SlowTransactions from certain URIs.

# 1.5.0

* Background Job instrumentation for Sidekiq and Sidekiq-backed ActiveJob
* Collecting backtraces on n+1 calls

# 1.4.6

* Defend against a nil

# 1.4.5

* Instrument Elasticsearch
* Instrument InfluxDB

# 1.4.4

* Instrument Mongoid
* Instrument Redis

# 1.4.3

* Add a to_s call to have HTTPClient work with URI objects.  Thanks to Nicolai for providing the change!

# 1.4.2

* Add HTTPClient instrumentation

# 1.4.1

* Fix JSON encoding of special characters

# 1.4.0

* Release JSON reporting

# 1.3.4

* Fix backtracking issue with on of the SQL sanitization regexes

# 1.3.3

* Handling nil scope in LayerSlowTransactionConverter

# 1.3.0

* Lazy metric naming for ActiveRecord calls

# 1.2.13

* SQL Sanitation-Related performance improvements:
  * Lazy sanitation of SQL queries: only running when needed (a slow transaction is recorded)
  * An SQL sanitation performance improvement (strip! vs. gsub!)
  * Removing the TRAILING_SPACES regex - not used across all db engines and adds a bit more overhead

# 1.2.12

* Add uri_reporting option to report bare path (as opposed to fullpath). Default is 'fullpath'; set to 'path' to avoid exposing URL parameters.

# 1.2.11

* Summarizing middleware instrumentation into a single metric for lower overhead.
* If monitoring isn't enabled:
  * In ScoutApm::Middleware, don't start the agent
  * Don't start background worker

# 1.2.10

* Improve exit handler. It wasn't being run during shutdown in some cases.

# 1.2.9

* Uses ActiveRecord::Base.configurations to access database adapter across all versions of Rails 3.0+.

# 1.2.8

* Enhance shutdown code to be sure we save current-minute metrics and minimize
  the amount of work necessary.

# 1.2.7

* Clarifying that Rails3 instrumentation also supports Rails4

# 1.2.6

* Fix a bug when determining the name of metrics for ActiveRecord queries

# 1.2.5

* Instrument ActionController::Base instead of ::Metal.  This allows us to
  track time spent in before and after filters, and requests that return early
  from before filters.
* Avoid parsing backtraces for requests that don't end up as Slow Transactions

# 1.2.4.1

* Reverting backtrace parser threshold back to 0.5 (same as < v1.2 agents)

# 1.2.4

* Removing layaway file validation in main thread
* Fixing :force so agent will start in tests
* Rate-limiting slow transactions to 10 per-reporting period

# 1.2.3

* Trimming metrics from slow requests if there are more than 10.

# 1.2.2

* Collapse middleware recordings to minimize payload size
* Limit slow transactions recorded in full detail each minute to prevent
  overloading payload.

# 1.2.1

* Fix a small issue where the middleware that attempts to start the agent could
  mistakenly detect that the agent was running when in fact it wasn't.

# 1.2.0

* Middleware tracing - Track time in the Rack middleware that Rails sets up
* Queue Time tracking - Track how much time is spent in the load balancer
* Solidify support for threaded app servers (such as Puma or Thin)
* Major refactor of internals to allow more flexibility for future features
* Several bug fixes

# 1.0.0

* General Availability
* More robust Application Server detection

# 0.9.7

* Added Cloud Foundry detection
* Added hostname config option
* Reporting PaaS in app server load (Heroku or Cloud Foundry).
* Fallback to a middleware to launch the agent if we can't detect the
  application server for any reason
* Added agent version to checkin data

# 0.9.6

* Fix more 1.8.7 syntax errors

# 0.9.5

* Fix 1.8.7 syntax error

# 0.9.4

* Detect database connection correctly on Rails 3.0.x
* Detect and warn if the old ScoutRails plugin is installed, since it causes an
  conflict.

# 0.9.3

* Parse SQL correctly when using PostGIS
* Quiet overly aggressive logging during startup.
  You can still turn up logging by setting the SCOUT_LOG_LEVEL environment variable to 'DEBUG'
* Various minor bug fixes and clarification of log messages

# 0.9.2

* Internal changes and bug fixes.

# 0.9.1.1

* Minor change in Stackprof processing code. Any exception that happens there
  should never propagate out to the application

# 0.9.1

Big set of features getting merged in for this release.

* StackProf support!  Get visibility into your Ruby code. On Ruby 2.1+, just
  add `gem 'stackprof'` to your Gemfile.
* Deploy tracking! Compare your application's response time, throughput and
  error rate between different releases.  At the bottom of your Capistrano
  deploy.rb file, add `require 'scout_apm'` and we do the rest.
* Log message overhaul. Removed a lot of the noise, clarified messages.

# 0.9.0

* Come out of alpha, and release a beta version.

# 0.1.16

* Initial support for Sinatra monitoring.

# 0.1.15

* Add new `application_root` option to override the autodetected location of
  the application.

# 0.1.14

* Add new `data_file` option to configuration, to control the location of the
  temporary data file.  Still defaults to log/scout_apm.db.  The file location
  must be readable and writeable by the owner of the Ruby process

# 0.1.13

* Fix support for ActiveRecord and ActionController instruments on Rails 2.3

# 0.1.12

* Fix Puma integration. Now detects both branches of preload_app! setting.
* Enhance Cpu instrumentation

# 0.1.11

* Post on-load application details in a background thread to prevent potential
  pauses during app boot

# 0.1.10

* Prevent instrumentation in non-web contexts. Prevents agent running in rails
  console, sidekiq, and similar contexts.
* Send active Gems with App Load message

# 0.1.9

* Added environment (production, development, etc) to App Load message
* Bugfix in Reporter class

# 0.1.8

* Ping APM on Application Load
* Fix compatibility with Ruby 1.8 and 1.9

# 0.1.7

* Ability to ignore child calls in instrumentation.

# 0.1.6

* Fix issues with Ruby 1.8.7 regexes

# 0.1.5

* SQL sanitization now collapses IN (?,?,?) to a single (?)

# 0.1.4

* Tweaks to Postgres query parsing
* Fix for missing scout_apm.yml file causing rake commands to fail because of a missing log file.

# 0.1.3.1

* Adds Puma support
* Fix for returning true for unicorn? and rainbows? when they are included in the Gemfile but not actually serving the app.

# 0.1.3

* Adds capacity calculation via "Instance/Capacity" metric.
* Tweaks tracing to still count a transaction if it results in a 500 error and includes it in accumulated time.
* Adds per-transaction error tracking (ex: Errors/Controller/widgets/index)

# 0.1.2

* Adds Heroku support:
  * Detects Heroku via the 'DYNO' environment variable
  * Defaults logger to STDOUT
  * uses the dyno name vs. the hostname as the hostname
* Environment vars with "SCOUT_" prefix override any settings specified in the config file.

# 0.1.1

* Store the start time of slow requests.

# 0.1.0

* Boom.
