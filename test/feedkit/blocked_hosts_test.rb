require "test_helper"

class Feedkit::BlockedHostsTest < Minitest::Test
  def test_should_block_a_listed_domain_and_its_subdomains
    mock_env("FEEDKIT_BLOCKED_HOSTS" => "example.com, Blocked.test.") do
      assert Feedkit::BlockedHosts.blocked?("example.com")
      assert Feedkit::BlockedHosts.blocked?("www.example.com")
      assert Feedkit::BlockedHosts.blocked?("WWW.EXAMPLE.COM.")
      assert Feedkit::BlockedHosts.blocked?("blocked.test")
    end
  end

  def test_should_not_block_a_domain_that_only_ends_with_the_same_letters
    mock_env("FEEDKIT_BLOCKED_HOSTS" => "example.com") do
      refute Feedkit::BlockedHosts.blocked?("notexample.com")
      refute Feedkit::BlockedHosts.blocked?("example.com.evil.test")
    end
  end

  def test_should_block_nothing_without_a_list
    mock_env("FEEDKIT_BLOCKED_HOSTS" => ",") do
      refute Feedkit::BlockedHosts.blocked?("example.com")
    end
    refute Feedkit::BlockedHosts.blocked?("example.com")
  end

  def test_socket_should_refuse_a_blocked_host_before_resolving_it
    mock_env("FEEDKIT_BLOCKED_HOSTS" => "example.com") do
      Feedkit::PrivateAddressCheck::Socket.stub(:addresses, ->(*) { flunk "a blocked host was resolved" }) do
        exception = assert_raises Feedkit::BlockedHost do
          Feedkit::PrivateAddressCheck::Socket.open("www.example.com", 80)
        end
        assert_includes exception.message, "www.example.com"
      end
    end
  end
end
