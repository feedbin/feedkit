require "test_helper"

class FeedkitTest < Minitest::Test
  def test_that_it_has_a_version_number
    refute_nil ::Feedkit::VERSION
  end

  def test_xml_feed
    url = "http://www.example.com/atom.xml"
    stub_request_file("atom.xml", url)

    result = ::Feedkit::Request.download(url)
    result.parse
  end

  def test_json_feed
    url = "http://www.example.com/feed.json"
    stub_request_file("feed.json", url)

    result = ::Feedkit::Request.download(url)
    result.parse
  end

  def test_json_feed_1_1
    url = "http://www.example.com/feed.json"
    stub_request_file("feed1_1.json", url)

    result = ::Feedkit::Request.download(url)
    parsed = result.parse

    assert_equal([{"name"=>"Chris Parrish"}], parsed.entries.first.to_entry.dig(:data, :json_feed, :authors))
    assert_equal([{"name"=>"Brent Simmons"}, {"name"=>"Chris Parrish"}], parsed.entries.last.to_entry.dig(:data, :json_feed, :authors))
    assert_equal(["one two", "three"], parsed.entries.last.to_entry.dig(:categories))
  end

  def test_bytes_that_are_not_the_stated_encoding_are_not_a_feed
    assert_raises ::Feedkit::NotFeed do
      ::Feedkit::Parser.parse!("\xFF\xFF\xFF".b, url: "http://www.example.com/feed", encoding: "Shift_JIS")
    end
  end
end
