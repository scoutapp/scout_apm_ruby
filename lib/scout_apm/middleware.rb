module ScoutApm
  class Middleware
    def initialize(app)
      @app = app
    end

    # If we get a web request in, then we know we're running in some sort of
    # app server: start reporting from this process.
    def call(env)
      begin
        ScoutApm::Agent.instance.ensure_reporting
      rescue => e
        ScoutApm::Agent.instance.context.logger.info("Failed to start via Middleware: #{e.message}\n\t#{e.backtrace.join("\n\t")}")
      end
      @app.call(env)
    end
  end
end
