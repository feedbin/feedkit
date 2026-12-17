# frozen_string_literal: true

require "digest"
require "base64"
require "http"
require_relative "errors"
require_relative "blocked_hosts"

module Feedkit
  class Request

    MAX_SIZE = 10 * 1024 * 1024
    DEFAULT_TIMEOUTS = {connect: 5, write: 5, read: 30}.freeze

    # Sessions are immutable and thread-safe, so the parts of the client
    # that never change between requests are built once and shared
    CLIENT = HTTP
      .timeout(**DEFAULT_TIMEOUTS)
      .encoding(Encoding::BINARY)

    AUTO_INFLATE_CLIENT = CLIENT.use(:auto_inflate)

    SSL_CONTEXT = OpenSSL::SSL::SSLContext.new.tap do |context|
      context.verify_mode = OpenSSL::SSL::VERIFY_NONE
      context.setup # finalizes and freezes the context so it is safe to share
    end

    VERIFIED_SSL_CONTEXT = OpenSSL::SSL::SSLContext.new.tap do |context|
      context.set_params
      context.setup
    end

    def self.download(url, **args)
      new(url, **args).download
    end

    def initialize(url, on_redirect: nil, auto_inflate: true, username: nil, password: nil, etag: nil, last_modified: nil, user_agent: nil, block_ssrf: false, verify_ssl: false, timeout: nil)
      @parsed_url    = BasicAuth.parse(url, username: username, password: password)
      @username      = @parsed_url.username
      @password      = @parsed_url.password
      @on_redirect   = on_redirect
      @auto_inflate  = auto_inflate
      @user_agent    = user_agent
      @last_modified = last_modified
      @etag          = etag
      @block_ssrf    = block_ssrf
      @verify_ssl    = verify_ssl
      @timeout       = timeout
      @redirects     = []
    end

    # The operator-managed curl allowlist takes precedence over HTTP client
    # options, including block_ssrf. These hosts explicitly opt into curl.
    def download
      BlockedHosts.check!(host)

      if curl_host?
        return Curl.download(@parsed_url.url)
      end

      response = request
      if response.status.code == 304
        # A 304 has no body, so there is nothing to write, checksum, or
        # persist — creating and unlinking a Tempfile would be wasted syscalls
        Response.new(tempfile: nil, response: response, parsed_url: @parsed_url, redirects: @redirects)
      else
        download_to_file(response)
      end
    rescue => exception
      request_error!(exception)
    ensure
      response&.connection&.close
    end

    def download_to_file(response)
      tempfile = Tempfile.new("request", binmode: true)
      size = 0
      response.body.each do |chunk|
        tempfile.write(chunk)
        size += chunk.bytesize
        chunk.clear # deallocate string
        break if size > MAX_SIZE
      end
      tempfile.flush
      tempfile.rewind

      Response.new(tempfile: tempfile, response: response, parsed_url: @parsed_url, redirects: @redirects)
    rescue
      tempfile&.close
      raise
    end

    def client
      http = @auto_inflate ? AUTO_INFLATE_CLIENT : CLIENT
      http = http.timeout(**DEFAULT_TIMEOUTS.merge(@timeout)) if @timeout
      http
        .headers(headers)
        .follow(max_hops: 4, on_redirect: on_redirect)
    end

    def headers
      Hash.new.tap do |hash|
        hash[:user_agent]        = @user_agent || "Feedbin"
        hash[:accept_encoding]   = "gzip"            if @auto_inflate
        hash[:if_none_match]     = @etag             unless @etag.nil?
        hash[:if_modified_since] = @last_modified    unless @last_modified.nil?
        hash[:authorization]     = basic_auth        unless basic_auth.nil?
      end
    end

    def basic_auth
      if @username && @password
        @basic_auth ||= "Basic " + Base64.strict_encode64("#{@username}:#{@password}")
      end
    end

    def on_redirect
      proc do |from, to|
        # Before the hop is requested: without block_ssrf the socket does not check.
        BlockedHosts.check!(to.uri.host)
        @redirects.push Redirect.new(status: from.status.code, from: from.uri.to_s, to: to.uri.to_s)
      end
    end

    def request
      response = client.get(@parsed_url.url, **request_options)
      response_error!(response) unless success?(response)
      response
    rescue => exception
      request_error!(exception)
    end

    def request_options
      options = {ssl_context: ssl_context}
      options[:socket_class] = PrivateAddressCheck::Socket if @block_ssrf
      options
    end

    def ssl_context
      @verify_ssl ? VERIFIED_SSL_CONTEXT : SSL_CONTEXT
    end

    def success?(response)
      response.status.success? || response.code == 304
    end

    def response_error!(response)
      args = [response.status.to_s, response]

      case response.code
      when 401 then raise Unauthorized.new(*args)
      when 404 then raise NotFound.new(*args)
      when 400..499 then raise ClientError.new(*args)
      when 500..599 then raise ServerError.new(*args)
      else raise ResponseError.new(*args)
      end
    end

    def request_error!(exception)
      case exception
      when HTTP::RequestError, Addressable::URI::InvalidURIError, URI::InvalidURIError
        raise InvalidUrl, exception.message
      # A header line the parser can't read, such as a server printing its own
      # error text into the headers, is a bad answer like any other the
      # connection gives. http already files ResponseHeaderError there.
      when HTTP::ConnectionError, HTTP::HeaderError
        raise ConnectionError, exception.message
      when HTTP::TimeoutError
        raise TimeoutError, exception.message
      when HTTP::StateError
        raise StateError, exception.message
      when HTTP::Redirector::TooManyRedirectsError
        raise TooManyRedirects, exception.message
      when OpenSSL::SSL::SSLError
        raise SSLError, exception.message
      when Zlib::BufError, Zlib::DataError
        raise ZlibError, exception.message
      else
        raise exception
      end
    end

    # Matches the host portion of an absolute URL. BasicAuth.parse has already
    # guaranteed a scheme, so a full Addressable parse per request just to
    # compare the host against a short operator-curated list is wasted work.
    HOST = %r{\A[a-z][a-z0-9+\-.]*://(?:[^/?#]*@)?([^/?#:]+)}i

    def url
      return @url if defined?(@url)
      @url = begin
        Addressable::URI.heuristic_parse(@parsed_url.url)
      rescue
        nil
      end
    end

    def host
      return @host if defined?(@host)
      @host = @parsed_url.url.to_s[HOST, 1]
    end

    def curl_host?
      return @curl_host if defined?(@curl_host)
      @curl_host = host_in_list?(ENV["FEEDKIT_CURL_HOSTS"])
    end

    def accept_header_host?
      return @accept_header_host if defined?(@accept_header_host)
      @accept_header_host = host_in_list?(ENV["FEEDKIT_ACCEPT_HOSTS"])
    end

    def host_in_list?(list)
      return false if list.nil?
      !host.nil? && list.split(",").include?(host)
    end
  end
end
