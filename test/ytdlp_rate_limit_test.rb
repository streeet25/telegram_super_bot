# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../lib/telegram_instwitter_bot/ytdlp_rate_limit'

class YtdlpRateLimitTest < Minitest::Test
  def setup
    @now = 100.0
    @limiter = YtdlpRateLimiter.new('Instagram', clock: -> { @now })
  end

  def block!
    capture_io { assert_raises(YtdlpRateLimited) { @limiter.reject_if_limited!('HTTP Error 429: Too Many Requests') } }
  end

  def test_explicit_http_429_variants_are_detected
    ['HTTP Error 429: Too Many Requests', '<HTTPError 429>', 'HTTP 429', 'HTTP status code: 429', '429: Too Many Requests'].each do |raw|
      capture_io do
        error = assert_raises(YtdlpRateLimited) { @limiter.reject_if_limited!(raw) }
        assert_equal 120, error.retry_after
        refute_kind_of YtdlpExtractionFailed, error
        assert_match(/Пришли ссылку ещё раз/, error.message)
      end
    end
  end

  def test_other_errors_or_video_titles_do_not_start_cooldown
    [nil, '', 'HTTP Error 400', 'HTTP Error 403: Forbidden', 'HTTP Error 4290',
     '429 days of summer', 'HTTP Error 500', 'No video could be found', 'Read timed out'].each do |raw|
      assert_nil @limiter.reject_if_limited!(raw)
      assert_nil @limiter.check!
    end
  end

  def test_checks_do_not_extend_cooldown_and_expire_at_boundary
    block!
    @now += 119.1
    assert_equal 1, assert_raises(YtdlpRateLimited) { @limiter.check! }.retry_after
    @now += 0.9
    assert_nil @limiter.check!
  end

  def test_local_cooldown_and_fresh_instagram_429_have_distinct_replies
    fresh = assert_raises(YtdlpRateLimited) { @limiter.reject_if_limited!('HTTP Error 429') }
    @now += 63
    waiting = assert_raises(YtdlpRateLimited) { @limiter.check! }
    assert_match(/429/, fresh.message)
    assert_match(/ещё на паузе/i, waiting.message)
    assert_match(/57 сек/, waiting.message)
    refute_equal fresh.message.sub('120', '57'), waiting.message
  end

  def test_new_in_flight_429_extends_cooldown
    block!
    @now += 60
    block!
    @now += 60
    assert_equal 60, assert_raises(YtdlpRateLimited) { @limiter.check! }.retry_after
  end

  def test_shared_cooldown_is_visible_to_all_workers
    block!
    results = 12.times.map do
      Thread.new do
        @limiter.check!
      rescue YtdlpRateLimited => error
        error.retry_after
      end
    end.map(&:value)
    assert_equal [120] * 12, results
  end

  def test_only_instagram_uses_this_cooldown
    assert_same INSTAGRAM_YTDLP_RATE_LIMITER, ytdlp_rate_limiter('Instagram')
    %w[YouTube Threads Twitter/X].each { |source| assert_nil ytdlp_rate_limiter(source) }
  end
end
