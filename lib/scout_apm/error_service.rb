require "net/http"
require "net/https"
require "uri"

module ScoutApm
  module ErrorService
    API_VERSION = "1"

    HEADERS = {
      "Content-type" => "application/json",
      "Accept" => "application/json"
    }

    # Public API to force a given exception to be captured.
    # Still obeys the ignore list. Delegates to ScoutApm::Error.capture, which
    # gives an unraised exception a backtrace and coerces a non-Hash env.
    def self.capture(exception, params = {})
      ScoutApm::Error.capture(exception, env: params)
    end

    def self.enabled?
      ScoutApm::Agent.instance.context.config.value("errors_enabled")
    end

    def self.disabled?
      !enabled?
    end
  end
end
