module ScoutApm
  module Rack
    def self.install!
      # Called once the app is set up, so the agent may report from here on.
      # Reporting starts on the first request (see TrackedRequest#real_request!).
      ScoutApm::Agent.instance.context.booted!
      ScoutApm::Agent.instance.arm
    end

    def self.transaction(endpoint_name, env)
      req = ScoutApm::RequestManager.lookup
      req.annotate_request(:uri => env["REQUEST_PATH"]) rescue nil
      req.context.add_user(:ip => env["REMOTE_ADDR"]) rescue nil

      layer = ScoutApm::Layer.new('Controller', endpoint_name)
      req.start_layer(layer)

      begin
        yield
      rescue
        req.error!
        raise
      ensure
        req.stop_layer
      end
    end
  end
end
