# frozen_string_literal: true

require_relative "errors"

module Feedkit
  # FEEDKIT_BLOCKED_HOSTS is a comma-separated list of domains that are never
  # connected to. A domain blocks its subdomains too: example.com blocks
  # www.example.com, but not notexample.com.
  module BlockedHosts
    module_function

    def check!(host)
      raise BlockedHost, "#{host} is blocked" if blocked?(host)
    end

    def blocked?(host)
      list = ENV["FEEDKIT_BLOCKED_HOSTS"]
      return false if list.nil? || host.nil?

      host = normalize(host)
      list.split(",").any? do |domain|
        domain = normalize(domain)
        !domain.empty? && (host == domain || host.end_with?(".#{domain}"))
      end
    end

    def normalize(host)
      host.to_s.strip.downcase.delete_suffix(".")
    end
  end
end
