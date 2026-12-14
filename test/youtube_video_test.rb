# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require 'ostruct'
require 'json'
require_relative '../lib/telegram_instwitter_bot/runtime_helpers'
require_relative '../lib/telegram_instwitter_bot/ytdlp'
require_relative '../lib/telegram_instwitter_bot/media_jobs'
require_relative '../lib/telegram_instwitter_bot/video_feed'
require_relative '../lib/telegram_instwitter_bot/youtube_shorts'

TWITTER_REGEX = %r{https?://(?:x|twitter)\.com/} unless defined?(TWITTER_REGEX)
INSTAGRAM_REGEX = %r{https?://(?:www\.)?instagram\.com/} unless defined?(INSTAGRAM_REGEX)
YTDLP_PROBE_TIMEOUT_SECONDS = 20 unless defined?(YTDLP_PROBE_TIMEOUT_SECONDS)
YTDLP_DOWNLOAD_TIMEOUT_SECONDS = 90 unless defined?(YTDLP_DOWNLOAD_TIMEOUT_SECONDS)
YTDLP_MAX_FILESIZE_BYTES = 49 * 1024 * 1024 unless defined?(YTDLP_MAX_FILESIZE_BYTES)
YTDLP_MAX_DURATION_SECONDS = 600 unless defined?(YTDLP_MAX_DURATION_SECONDS)
YTDLP_MAX_DOWNLOAD_FILESIZE_BYTES = 150 * 1024 * 1024 unless defined?(YTDLP_MAX_DOWNLOAD_FILESIZE_BYTES)

class YoutubeVideoTest < Minitest::Test
  ID = 'BaW_jenozKc'
  URL = "https://www.youtube.com/watch?v=#{ID}"

  def setup
    @saved_format = ENV.delete('YTDLP_FORMAT')
  end

  def teardown
    @saved_format ? ENV['YTDLP_FORMAT'] = @saved_format : ENV.delete('YTDLP_FORMAT')
  end

  def variants
    [URL, "http://m.youtube.com/watch?si=track&v=#{ID}&list=playlist&t=42",
     "https://youtu.be/#{ID}?si=track", "https://www.youtube.com/shorts/#{ID}/?feature=share",
     "https://www.youtube.com/embed/#{ID}", "https://music.youtube.com/watch?v=#{ID}"]
  end

  def test_normalizes_all_supported_variants_to_one_video
    variants.each do |url|
      assert_equal ID, youtube_video_reference(url)[:id]
      assert_equal URL, youtube_video_reference(url)[:url]
    end
  end

  def test_rejects_playlists_channels_ambiguous_urls_and_lookalike_hosts
    ['https://youtube.com/playlist?list=123', 'https://youtube.com/@channel', 'https://youtube.com/watch',
     'https://youtu.be/', 'https://youtube.com/watch?v=abc&v=def', 'https://youtube.com/watch?v=abc%2Fdef',
     'https://youtube.com.evil.test/watch?v=abc', 'https://evil.test/youtube.com/shorts/abc',
     'https://youtube.com@evil.test/watch?v=abc', 'https://user@youtube.com/watch?v=abc',
     'https://youtube.com:8080/watch?v=abc', 'file:///youtube.com/watch?v=abc', 'not a URL'].each do |url|
      assert_nil youtube_video_reference(url), url
    end
  end

  def test_five_minutes_is_inclusive_but_not_one_fraction_more
    [1, 299.99, 300, '300.0'].each { |duration| validate_youtube_duration!(duration) }
    [300.01, 301, 600].each do |duration|
      assert_raises(YouTubeVideoTooLong) { validate_youtube_duration!(duration) }
    end
  end

  def test_missing_invalid_or_nonfinite_duration_fails_closed
    [nil, '', 0, -1, 'unknown', Float::NAN, Float::INFINITY].each do |duration|
      assert_raises(MediaDownloadBlocked) { validate_youtube_duration!(duration) }
    end
  end

  def with_download(metadata_duration:, file_duration:)
    path = nil
    runner = lambda do |url, prefix, **options|
      assert_equal URL, url
      assert_equal 'yt_video_', prefix
      assert_equal true, options[:require_success]
      assert_equal ['--ignore-no-formats-error'], options[:probe_extra_args]
      options.fetch(:metadata_validator).call(playable_info(metadata_duration))
      path = File.join(Dir.mktmpdir(prefix), 'video.mp4')
      File.write(path, 'fixture')
      path
    end
    probe = ->(file) { assert_equal path, file; { 'format' => { 'duration' => file_duration } } }
    stub(:download_video_with_ytdlp, runner) do
      stub(:probe_media_streams, probe) { yield -> { path } }
    end
  ensure
    cleanup_media_path(path) if path
  end

  def playable_info(duration = 37)
    { 'duration' => duration, 'live_status' => 'not_live', 'formats' => [
      { 'vcodec' => 'h264', 'acodec' => 'aac', 'ext' => 'mp4', 'protocol' => 'https', 'url' => 'https://media.example.invalid/video.mp4' }
    ] }
  end

  def with_pipeline(info:, legacy_runtime: false, probe_error: nil, download_error: nil, probe_warning: nil)
    @commands, @temporary_dirs = [], []
    result_path = nil
    runner = lambda do |*args, **_limits|
      @commands << args
      error = args.include?('--dump-json') ? probe_error : download_error
      if (index = args.index('-o'))
        path = args[index + 1].sub('%(id)s.%(ext)s', 'fixture.mp4')
        @temporary_dirs << File.dirname(path)
        File.write(path, 'fixture')
      end
      stderr = error || (args.include?('--dump-json') ? probe_warning : nil)
      OpenStruct.new(status: OpenStruct.new(success?: error.nil?), stdout: JSON.generate(info), stderr: stderr.to_s,
                     timed_out: false, limit_exceeded: false)
    end
    executable = lambda do |name|
      case name
      when 'yt-dlp-youtube' then '/usr/local/bin/yt-dlp-youtube' unless legacy_runtime
      when 'yt-dlp' then '/usr/local/bin/yt-dlp'
      end
    end
    stub(:find_executable, executable) do
      stub(:ytdlp_network_args, []) do
        stub(:ytdlp_cookie_args, ['--cookies', '/private/fixture.txt']) do
          stub(:download_filesize_limit_arg, '150M') do
            stub(:download_dir_limit_bytes, 300 * 1024 * 1024) do
              stub(:prepare_video_for_telegram, ->(path, _) { path }) do
                stub(:probe_media_streams, { 'format' => { 'duration' => '37' } }) do
                  stub(:run_command_with_limits, runner) do
                    capture_io { yield -> { result_path = download_youtube_video(URL) } }
                  end
                end
              end
            end
          end
        end
      end
    end
  ensure
    cleanup_media_path(result_path)
    Array(@temporary_dirs).each { |dir| FileUtils.remove_entry(dir) if Dir.exist?(dir) }
  end

  def test_long_storyboard_only_video_is_rejected_before_formats_and_bytes
    info = { 'duration' => 2836, 'vcodec' => 'none', 'formats' => [
      { 'vcodec' => 'none', 'ext' => 'mhtml', 'protocol' => 'mhtml', 'url' => 'https://example.invalid/preview' }
    ] }
    with_pipeline(info: info) do |download|
      assert_nil download.call
      assert_equal 1, @commands.size
      assert_empty @temporary_dirs
    end
  end

  def test_short_video_with_missing_storyboard_or_audio_only_formats_does_not_download
    [[], [{ 'vcodec' => 'none', 'url' => 'audio' }],
     [{ 'vcodec' => 'none', 'protocol' => 'mhtml', 'url' => 'preview' }]].each do |formats|
      with_pipeline(info: { 'duration' => 37, 'formats' => formats }) do |download|
        error = assert_raises(MediaDownloadBlocked) { download.call }
        assert_match(/YouTube.*видеоформаты/, error.message)
        assert_equal 1, @commands.size
        assert_empty @temporary_dirs
      end
    end
  end

  def test_missing_duration_is_rejected_before_format_validation
    with_pipeline(info: { 'formats' => [] }) do |download|
      error = assert_raises(MediaDownloadBlocked) { download.call }
      assert_match(/проверить длительность/, error.message)
      assert_equal 1, @commands.size
      assert_empty @temporary_dirs
    end
  end

  def test_missing_duration_is_not_masked_by_a_generic_no_formats_warning
    with_pipeline(info: { 'duration' => nil, 'formats' => [] }, probe_warning: 'WARNING: No video formats found!') do |download|
      error = assert_raises(MediaDownloadBlocked) { download.call }
      assert_match(/проверить длительность/, error.message)
      assert_equal 1, @commands.size
      assert_empty @temporary_dirs
    end
  end

  def test_successful_probe_with_storyboards_preserves_challenge_cause_without_raw_warning
    warning = 'WARNING: n challenge solving failed; https://example.invalid/?sessionid=fixture_secret'
    with_pipeline(info: { 'duration' => 37, 'formats' => [{ 'vcodec' => 'none', 'protocol' => 'mhtml' }] },
                  probe_warning: warning) do |download|
      error = assert_raises(MediaDownloadBlocked) { download.call }
      assert_match(/проверку YouTube/, error.message)
      refute_match(/fixture_secret|https:|sessionid/, error.message)
      assert_equal 1, @commands.size
      refute_includes @commands.first, '--no-warnings'
      assert_empty @temporary_dirs
    end
  end

  def test_long_video_still_rejected_by_duration_before_successful_probe_challenge_warning
    with_pipeline(info: { 'duration' => 2836, 'formats' => [] }, probe_warning: 'WARNING: n challenge solving failed') do |download|
      assert_nil download.call
      assert_equal 1, @commands.size
      assert_empty @temporary_dirs
    end
  end

  def test_successful_probe_without_formats_preserves_access_warning
    with_pipeline(info: { 'duration' => 37, 'formats' => [] }, probe_warning: 'WARNING: Sign in to confirm your age') do |download|
      error = assert_raises(MediaDownloadBlocked) { download.call }
      assert_match(/требует вход/, error.message)
      assert_equal 1, @commands.size
    end
  end

  def test_missing_duration_does_not_mask_known_access_failure
    with_pipeline(info: { 'duration' => nil, 'formats' => [] }, probe_warning: 'WARNING: Sign in to confirm your age') do |download|
      error = assert_raises(MediaDownloadBlocked) { download.call }
      assert_match(/требует вход/, error.message)
      assert_equal 1, @commands.size
      assert_empty @temporary_dirs
    end
  end

  def test_missing_duration_does_not_mask_known_live_status
    %w[is_live is_upcoming was_live post_live].each do |status|
      with_pipeline(info: playable_info(nil).merge('live_status' => status)) do |download|
        error = assert_raises(MediaDownloadBlocked) { download.call }
        assert_match(/Трансляции/, error.message)
        assert_equal 1, @commands.size
        assert_empty @temporary_dirs
      end
    end
  end

  def test_confirmed_overlong_duration_still_precedes_live_and_access_failures
    %w[not_live is_live was_live].each do |status|
      with_pipeline(info: { 'duration' => 301, 'live_status' => status, 'formats' => [] },
                    probe_warning: 'WARNING: Sign in to confirm your age') do |download|
        assert_nil download.call
        assert_equal 1, @commands.size
        assert_empty @temporary_dirs
      end
    end
  end

  def test_partial_warning_with_playable_formats_cannot_bypass_unknown_duration
    with_pipeline(info: playable_info(nil), probe_warning: 'WARNING: Signature solving failed: Some formats may be missing') do |download|
      error = assert_raises(MediaDownloadBlocked) { download.call }
      assert_match(/проверить длительность/, error.message)
      assert_equal 1, @commands.size
      assert_empty @temporary_dirs
    end
  end

  def test_partial_challenge_warning_does_not_block_available_playable_formats
    with_pipeline(info: playable_info, probe_warning: 'WARNING: n challenge solving failed: Some formats may be missing') do |download|
      assert File.file?(download.call)
      assert_equal 2, @commands.size
      assert_includes @commands.last, '--no-warnings'
    end
  end

  def test_live_upcoming_and_archived_streams_never_reach_download
    %w[is_live is_upcoming was_live post_live].each do |status|
      with_pipeline(info: playable_info.merge('live_status' => status)) do |download|
        error = assert_raises(MediaDownloadBlocked) { download.call }
        assert_match(/Трансляции/, error.message)
        assert_equal 1, @commands.size
        assert_empty @temporary_dirs
      end
    end
  end

  def test_dedicated_runtime_used_for_probe_and_download_with_probe_only_relaxation
    with_pipeline(info: playable_info) do |download|
      assert File.file?(download.call)
      assert_equal 2, @commands.size
      @commands.each do |args|
        assert_equal '/usr/local/bin/yt-dlp-youtube', args.first
        assert_equal '/private/fixture.txt', args[args.index('--cookies') + 1]
      end
      assert_includes @commands.first, '--ignore-no-formats-error'
      refute_includes @commands.last, '--ignore-no-formats-error'
      assert_includes @commands.last, '--match-filter'
      assert_equal '150M', @commands.last[@commands.last.index('--max-filesize') + 1]
    end
  end

  def test_development_environment_can_use_existing_runtime
    with_pipeline(info: playable_info, legacy_runtime: true) do |download|
      assert File.file?(download.call)
      assert_equal ['/usr/local/bin/yt-dlp'] * 2, @commands.map(&:first)
    end
  end

  def test_extraction_errors_have_specific_youtube_messages_without_version_hint
    {
      'Requested format is not available' => /видеоформаты/,
      'No video formats found' => /видеоформаты/,
      'n challenge solving failed' => /проверку YouTube/,
      'TypeError: a.addOnDisposeCallback is not a function' => /проверку YouTube/,
      'Sign in to confirm you are not a bot' => /требует вход/,
      'HTTP Error 403: Forbidden' => /требует вход/,
      'HTTP Error 429: Too Many Requests' => /ограничил запросы/,
      'Video unavailable' => /недоступно для скачивания/
    }.each do |raw, expected|
      with_pipeline(info: playable_info, probe_error: raw) do |download|
        error = assert_raises(YtdlpExtractionFailed) { download.call }
        assert_match expected, error.message
        refute_match(/версию|лог ошибки/, error.message)
        assert_equal 1, @commands.size
      end
    end
  end

  def test_failed_probe_logs_only_a_typed_reason_not_signed_urls_or_session_details
    raw = 'WARNING: n challenge solving failed https://media.example.invalid/?sessionid=fixture_secret&sig=signed_secret'
    with_pipeline(info: playable_info, probe_error: raw) do |download|
      output = capture_io do
        error = assert_raises(YtdlpExtractionFailed) { download.call }
        assert_match(/проверку YouTube/, error.message)
        refute_match(/fixture_secret|signed_secret|sessionid|https:/, error.message)
      end.join
      assert_match(/YouTube.*challenge/, output)
      refute_match(/fixture_secret|signed_secret|sessionid|https:/, output)
      assert_equal 1, @commands.size
    end
  end

  def test_failed_download_logs_only_a_typed_reason_not_signed_urls_or_session_details
    raw = 'ERROR: n challenge solving failed https://media.example.invalid/?sessionid=fixture_secret&sig=signed_secret'
    with_pipeline(info: playable_info, download_error: raw) do |download|
      output = capture_io do
        error = assert_raises(YtdlpExtractionFailed) { download.call }
        assert_match(/проверку YouTube/, error.message)
        refute_match(/fixture_secret|signed_secret|sessionid|https:/, error.message)
      end.join
      assert_match(/YouTube.*challenge/, output)
      refute_match(/fixture_secret|signed_secret|sessionid|https:/, output)
      @temporary_dirs.each { |dir| refute Dir.exist?(dir) }
    end
  end

  def assert_probe_failure_cause(raw, expected, absent: nil)
    # --ignore-no-formats-error can either return metadata with warnings or fail.
    # Both paths must retain the real cause without downloading media.
    [{ probe_warning: raw }, { probe_error: raw }].each do |options|
      with_pipeline(info: { 'duration' => 37, 'formats' => [] }, **options) do |download|
        error = assert_raises(MediaDownloadBlocked) { download.call }
        assert_match expected, error.message
        refute_match absent, error.message if absent
        assert_equal 1, @commands.size
        assert_empty @temporary_dirs
      end
    end
  end

  def test_signature_solving_failure_takes_precedence_over_missing_formats
    assert_probe_failure_cause("Signature solving failed: Some formats may be missing.\nOnly images are available for download.",
                               /проверку YouTube/)
  end

  def test_textual_rate_limit_is_not_mislabeled_as_observed_http_429
    assert_probe_failure_cause("The current session has been rate-limited by YouTube for up to an hour.\nNo video formats found!",
                               /ограничил запросы/, absent: /429/)
  end

  def test_unavailable_video_takes_precedence_over_missing_formats
    assert_probe_failure_cause("Video unavailable.\nNo video formats found!\nRequested format is not available",
                               /недоступно для скачивания/)
  end

  def test_unsupported_cookie_client_warning_does_not_mask_challenge_failure_as_authentication
    assert_probe_failure_cause("Skipping client since it does not support cookies\nn challenge solving failed",
                               /проверку YouTube/, absent: /требует вход/)
  end

  def test_hypothetical_403_warning_does_not_mask_signature_failure_as_authentication
    warning = 'web client https formats require a GVS PO Token which was not provided. They will be skipped as they may yield HTTP Error 403.'
    assert_probe_failure_cause("#{warning}\nSignature solving failed: Some formats may be missing",
                               /проверку YouTube/, absent: /требует вход/)
  end

  def test_actual_403_remains_an_access_failure_alongside_hypothetical_403_and_signature_warning
    warning = 'web client https formats require a GVS PO Token which was not provided. They will be skipped as they may yield HTTP Error 403.'
    assert_probe_failure_cause("#{warning}\nSignature solving failed: Some formats may be missing\nERROR: HTTP Error 403: Forbidden",
                               /требует вход/)
  end

  def test_explicit_captcha_requirement_precedes_generic_unavailable_and_format_messages
    warning = 'YouTube is requiring a captcha challenge before playback'
    [warning, "Video unavailable. #{warning}\nNo video formats found!"].each do |raw|
      assert_probe_failure_cause(raw, /проверку YouTube/)
    end
  end

  def test_confirmed_overlong_duration_still_precedes_a_captcha_requirement
    with_pipeline(info: { 'duration' => 301, 'formats' => [] },
                  probe_warning: 'Video unavailable. YouTube is requiring a captcha challenge before playback') do |download|
      assert_nil download.call
      assert_equal 1, @commands.size
      assert_empty @temporary_dirs
    end
  end

  def test_download_format_failure_is_descriptive_and_cleans_all_partial_files
    with_pipeline(info: playable_info, download_error: 'Requested format is not available') do |download|
      error = assert_raises(YtdlpExtractionFailed) { download.call }
      assert_match(/YouTube.*видеоформаты/, error.message)
      assert_equal default_ytdlp_formats.size, @temporary_dirs.size
      @temporary_dirs.each { |dir| refute Dir.exist?(dir) }
    end
  end

  def test_metadata_limit_is_checked_before_downloading_bytes
    with_download(metadata_duration: 301, file_duration: '10') do |path|
      assert_nil download_youtube_video(URL)
      assert_nil path.call
    end
  end

  def test_unknown_file_duration_is_still_reported_and_file_removed
    with_download(metadata_duration: 299, file_duration: nil) do |path|
      _sends, notices = run_job(type: :video_link_batch, items: extract_video_link_items(URL))
      assert_equal 1, notices.size
      assert_match(/проверить длительность/, notices.first)
      refute Dir.exist?(File.dirname(path.call))
    end
  end

  def test_overlong_file_is_silently_skipped_and_removed
    with_download(metadata_duration: 299, file_duration: '300.1') do |path|
      assert_equal [[], []], run_job(type: :video_link_batch, items: extract_video_link_items(URL))
      refute Dir.exist?(File.dirname(path.call))
    end
  end

  def test_successful_file_is_kept_for_telegram_delivery
    with_download(metadata_duration: 300, file_duration: '300.0') do |path|
      result = download_youtube_video(URL)
      assert_equal path.call, result
      assert File.file?(result)
    end
  end

  def test_overlong_youtube_links_are_silent_in_batches_and_legacy_shorts_jobs
    with_download(metadata_duration: 301, file_duration: '301') do |path|
      [URL, variants[2], variants[3]].each do |link|
        assert_equal [[], []], run_job(type: :video_link_batch, items: extract_video_link_items(link))
      end
      assert_equal [[], []], run_job(type: :youtube_shorts_video, link: variants[3])
      assert_nil path.call
    end
  end

  def test_unavailable_youtube_is_a_visible_error_not_a_silent_text_post_skip
    stub(:download_video_with_ytdlp, ->(*) { raise MediaWithoutVideo, 'no video' }) do
      error = assert_raises(MediaDownloadBlocked) { download_youtube_video(URL) }
      assert_match(/YouTube не отдал видео/, error.message)
    end
  end

  def test_equivalent_links_merge_choices_and_minus_wins_without_changing_other_links
    items = extract_video_link_items("+ #{variants[2]} - #{URL} https://www.instagram.com/reel/fixture/ #{URL}&si=x")
    assert_equal [:youtube, :instagram], items.map { |item| item[:source] }
    assert_equal [:skip, :default], items.map { |item| item[:feed_choice] }
    assert_equal URL, items.first[:link]
    assert_equal 'https://www.instagram.com/reel/fixture/', items.last[:link]
    assert_equal :youtube_shorts, extract_video_link_items(variants[3]).first[:source]
  end

  def test_canonical_feed_fingerprint_matches_older_shorts_receipts
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'video.mp4'); File.write(path, 'fixture')
      expected = "url:#{Digest::SHA256.hexdigest("yt:#{ID}")}"
      variants.each { |url| assert_includes video_feed_keys(url, path), expected }
      refute_equal video_feed_keys(URL, path), video_feed_keys('https://youtube.com/watch?v=another', path)
    end
  end

  def run_job(job)
    sends, notices = [], []
    send_video = ->(_bot, _chat, path, *_, **opts) { sends << opts if path }
    stub(:safe_send_message, ->(*args) { notices << args.last }) do
      stub(:send_video_file, send_video) do
        stub(:send_video_album, ->(*) { flunk 'unexpected album' }) do
          capture_io { process_media_job(nil, job.merge(chat_id: 1)) }
        end
      end
    end
    [sends, notices]
  end

  def test_delivery_preserves_per_video_controls_and_silently_excludes_overlong_clip
    items = [{ source: :youtube, link: URL, feed_control: :ignored },
             { source: :threads, link: 'other', feed_control: :control, feed_context: { one_off: true } }]
    with_download(metadata_duration: 301, file_duration: '301') do
      stub(:download_threads_video, 'fixture') do
        stub(:video_upload_metadata, {}) do
          sends, notices = run_job(type: :video_link_batch, items: items)
          assert_empty notices
          assert_equal 1, sends.size
          assert_equal 'other', sends.first[:source_link]
          assert_equal :control, sends.first[:feed_control]
          assert_equal({ one_off: true }, sends.first[:feed_context])
        end
      end
    end
  end
end
