# frozen_string_literal: true

require 'minitest/autorun'
require 'ostruct'
require_relative '../lib/telegram_instwitter_bot/runtime_helpers'
require_relative '../lib/telegram_instwitter_bot/video_feed'

class VideoFeedConnectionTest < Minitest::Test
  class Stop < StandardError; end
  class ApiError < StandardError
    attr_reader :data
    def initialize(code, retry_after = nil)
      @data = { 'error_code' => code, 'parameters' => { 'retry_after' => retry_after } }
      super('sensitive error detail must not be logged')
    end
  end

  def test_timeout_retries_exponentially_with_a_five_minute_ceiling
    delays = (0..10).map { |n| video_feed_connection_retry_delay(Timeout::Error.new, n) }
    assert_equal [5, 10, 20, 40, 80, 160, 300, 300, 300, 300, 300], delays
    [SocketError.new, Errno::ECONNRESET.new, Errno::ENETUNREACH.new].each do |error|
      assert_equal 5, video_feed_connection_retry_delay(error, 0)
    end
  end

  def test_rate_limit_honors_retry_after_even_above_backoff_cap
    assert_equal 900, video_feed_connection_retry_delay(ApiError.new(429, 900), 10)
    assert_equal 5, video_feed_connection_retry_delay(ApiError.new(429), 0)
    [500, 502, 503, 504].each { |code| assert_equal 10, video_feed_connection_retry_delay(ApiError.new(code), 1) }
  end

  def test_permanent_errors_do_not_loop_or_reset_state
    [400, 401, 403, 404, 409].each { |code| assert_nil video_feed_connection_retry_delay(ApiError.new(code), 0) }
    [VideoFeedError.new('bad state'), JSON::ParserError.new, Errno::EACCES.new, Errno::ENOSPC.new, RuntimeError.new].each do |error|
      assert_nil video_feed_connection_retry_delay(error, 0)
    end
  end

  def test_proxy_status_is_supported_and_string_mentions_are_not
    error = Class.new(StandardError) { def response; { status: 503 }; end }.new
    assert_equal 5, video_feed_connection_retry_delay(error, 0)
    assert_nil video_feed_connection_retry_delay(RuntimeError.new('timeout 503'), 0)
  end

  def test_reconnects_once_then_keeps_the_same_store_and_worker
    calls, processed, delays = 0, 0, []
    feed = Object.new
    feed.define_singleton_method(:process_next) { processed += 1 }
    connector = lambda do |target|
      assert_equal '@fixture', target
      calls += 1
      raise Timeout::Error if calls == 1
      raise ApiError.new(503) if calls == 2
      feed
    end
    sleeper = lambda do |delay|
      delays << delay
      if delay == 2
        assert_same feed, video_feed
        assert_equal :ready, @video_feed_startup_state
        raise Stop if processed == 2
      else
        assert_nil video_feed
        assert_equal :connecting, @video_feed_startup_state
      end
    end
    out, = capture_io { assert_raises(Stop) { run_video_feed_connection('@fixture', connector: connector, sleeper: sleeper) } }
    assert_equal 3, calls
    assert_equal 2, processed
    assert_equal [5, 10, 2, 2], delays
    assert_equal 1, out.scan('Video feed enabled:').size
    refute_includes out, 'sensitive error detail'
  end

  def test_invalid_state_disables_without_sleep_or_retry
    capture_io do
      run_video_feed_connection('@fixture', connector: ->(_) { raise JSON::ParserError }, sleeper: ->(_) { flunk 'Retry on corrupt state' })
    end
    assert_nil video_feed
    assert_equal :disabled, @video_feed_startup_state
  end

  def test_worker_error_does_not_recreate_store_or_duplicate_publishers
    calls = 0
    feed = Object.new
    feed.define_singleton_method(:process_next) { raise Timeout::Error }
    capture_io do
      assert_raises(Stop) do
        run_video_feed_connection('@fixture', connector: ->(_) { calls += 1; feed }, sleeper: ->(delay) { assert_equal 2, delay; raise Stop })
      end
    end
    assert_equal 1, calls
    assert_same feed, video_feed
  end

  def test_start_is_nonblocking_and_idempotent
    old = ENV['VIDEO_FEED_CHANNEL']; ENV['VIDEO_FEED_CHANNEL'] = '@fixture'
    entered, release = Queue.new, Queue.new
    stub(:run_video_feed_connection, ->(target) { entered << target; release.pop }) do
      first = start_video_feed(nil)
      assert_equal '@fixture', Timeout.timeout(2) { entered.pop }
      assert_same first, start_video_feed(nil)
      assert_equal :connecting, @video_feed_startup_state
      release << true
      assert first.join(2)
    end
  ensure
    @video_feed_worker&.kill
    @video_feed_worker&.join
    old ? ENV['VIDEO_FEED_CHANNEL'] = old : ENV.delete('VIDEO_FEED_CHANNEL')
  end

  def test_unconfigured_destination_does_not_create_a_thread
    old = ENV.delete('VIDEO_FEED_CHANNEL')
    assert_nil start_video_feed(nil)
    assert_nil @video_feed_worker
  ensure
    ENV['VIDEO_FEED_CHANNEL'] = old if old
  end

  def test_waiting_privacy_command_explains_recovery_without_changing_preferences
    @video_feed_startup_state = :connecting
    message = OpenStruct.new(chat: OpenStruct.new(id: 10, type: 'private'), from: OpenStruct.new(is_bot: false))
    replies = []
    stub(:safe_send_message, ->(*args) { replies << args.last }) do
      assert handle_video_feed_privacy_command(nil, message, '/privacy')
    end
    assert_match(/переподключаюсь/, replies.first)
    @video_feed_startup_state = :disabled
    assert_equal 'Лента сейчас отключена. Видео не публикуются.', video_feed_unavailable_message
  end
end
