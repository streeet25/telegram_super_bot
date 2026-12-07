# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require 'ostruct'
require 'json'
require_relative '../lib/telegram_instwitter_bot/runtime_helpers'
require_relative '../lib/telegram_instwitter_bot/ytdlp'

class MediaDownloadBlocked < StandardError; end unless defined?(MediaDownloadBlocked)
class MediaWithoutVideo < StandardError; end unless defined?(MediaWithoutVideo)
YTDLP_PROBE_TIMEOUT_SECONDS = 20 unless defined?(YTDLP_PROBE_TIMEOUT_SECONDS)
YTDLP_DOWNLOAD_TIMEOUT_SECONDS = 90 unless defined?(YTDLP_DOWNLOAD_TIMEOUT_SECONDS)
YTDLP_MAX_FILESIZE_BYTES = 96 * 1024 * 1024 unless defined?(YTDLP_MAX_FILESIZE_BYTES)
ENABLE_INSTAGRAM_LEGACY_FETCH = false unless defined?(ENABLE_INSTAGRAM_LEGACY_FETCH)

class YtdlpDownloadTest < Minitest::Test
  def setup
    @saved_format = ENV.delete('YTDLP_FORMAT')
    @calls, @dirs, @upload_limits = [], [], []
    @snapshots = []
    @now = 100.0
    @limiter = YtdlpRateLimiter.new('Instagram', clock: -> { @now })
  end

  def teardown
    @saved_format ? ENV['YTDLP_FORMAT'] = @saved_format : ENV.delete('YTDLP_FORMAT')
    @dirs.each { |dir| FileUtils.remove_entry(dir) if Dir.exist?(dir) }
  end

  def download(outcome = :success, use_cookies: true, extra_args: [], source_name: 'test', info: { 'id' => 'fixture' }, instagram_wrapper: false,
               probe_extra_args: [], metadata_validator: nil, ytdlp_executable: nil, probe_warning: nil, &metadata_block)
    runner = lambda do |*args, **limits|
      @calls << [args, limits]
      current_outcome = outcome.is_a?(Array) ? outcome.shift : outcome
      raise 'Unexpected extra yt-dlp call' unless current_outcome
      if (index = args.index('-o'))
        if (info_option = args.index('--load-info-json'))
          snapshot_path = args.fetch(info_option + 1)
          @snapshots << [snapshot_path, File.stat(snapshot_path).mode & 0o777, JSON.parse(File.read(snapshot_path))]
        end
        file = args[index + 1].sub('%(id)s.%(ext)s', 'fixture.mp4')
        @dirs << File.dirname(file)
        File.write(file, 'merged fixture') unless current_outcome == :filesize_skip
        output = [:filesize_error, :filesize_skip].include?(current_outcome) ? 'File is larger than max-filesize' : ''
        output = 'HTTP Error 429: Too Many Requests https://media.invalid/?signature=private-fixture' if current_outcome == :download_429
        if current_outcome == :other_worker_429
          begin
            @limiter.reject_if_limited!('HTTP Error 429')
          rescue YtdlpRateLimited
            # A different worker's failure while our request was in flight.
          end
        end
        OpenStruct.new(status: OpenStruct.new(success?: [:success, :filesize_skip].include?(current_outcome)), stdout: output, stderr: '',
                       timed_out: current_outcome == :timeout, limit_exceeded: current_outcome == :limit)
      else
        error = case current_outcome
                when :probe_error then 'HTTP Error 400: Bad Request'
                when :probe_429 then 'HTTP Error 429: Too Many Requests'
                else ''
                end
        OpenStruct.new(status: OpenStruct.new(success?: error.empty?), stdout: JSON.generate(info),
                       stderr: error.empty? ? probe_warning.to_s : error, timed_out: false)
      end
    end
    stub(:find_executable, '/usr/bin/yt-dlp') do
      stub(:ytdlp_network_args, []) do
        stub(:ytdlp_cookie_args, ['--cookies', '/private/cookies.txt']) do
          stub(:validate_ytdlp_media_info!, nil) do
            stub(:download_filesize_limit_arg, '150M') do
              stub(:download_dir_limit_bytes, 300 * 1024 * 1024) do
                stub(:prepare_video_for_telegram, ->(file, limit) { @upload_limits << limit; file }) do
                  stub(:run_command_with_limits, runner) do
                    stub(:ytdlp_rate_limiter, ->(source) { @limiter if source == 'Instagram' }) do
                      if instagram_wrapper
                        download_instagram_video_with_ytdlp('https://www.instagram.com/reel/fixture/')
                      else
                        download_video_with_ytdlp('https://example.invalid/post', 'yt_formats_', require_success: true,
                                                 use_cookies: use_cookies, extra_args: extra_args, source_name: source_name,
                                                 probe_extra_args: probe_extra_args, metadata_validator: metadata_validator,
                                                 ytdlp_executable: ytdlp_executable, &metadata_block)
                      end
                    end
                  end
                end
              end
            end
          end
        end
      end
    end
  end

  def test_merge_selection_preserves_limits_cookies_and_first_entry
    file = download
    assert_equal 'merged fixture', File.read(file)
    assert_equal 2, @calls.size
    args, limits = @calls.last
    assert_equal default_ytdlp_formats.first, args[args.index('-f') + 1]
    assert_includes args[args.index('-f') + 1], '+bestaudio'
    assert_equal 'mp4', args[args.index('--merge-output-format') + 1]
    assert_equal '150M', args[args.index('--max-filesize') + 1]
    assert_equal 90, limits[:timeout_seconds]
    assert_equal 300 * 1024 * 1024, limits[:max_dir_bytes]
    assert_equal File.dirname(file), limits[:watched_dir]
    @calls.each do |command, _|
      assert_equal '1', command[command.index('--playlist-items') + 1]
      assert_equal '/private/cookies.txt', command[command.index('--cookies') + 1]
    end
  end

  def test_metadata_callback_keeps_path_return_value_and_uses_existing_probe
    infos = []
    file = download { |info| infos << info }
    assert File.file?(file)
    assert_equal [{ 'id' => 'fixture' }], infos
    assert_equal 2, @calls.size
  end

  def test_optional_runtime_and_probe_only_flags_do_not_leak_into_download
    validator_infos = []
    download(ytdlp_executable: '/isolated/yt-dlp', probe_extra_args: ['--ignore-no-formats-error'],
             metadata_validator: ->(info) { validator_infos << info; assert_equal 1, @calls.size })
    assert_equal [{ 'id' => 'fixture' }], validator_infos
    assert_equal ['/isolated/yt-dlp'] * 2, @calls.map { |args, _| args.first }
    assert_includes @calls.first.first, '--ignore-no-formats-error'
    refute_includes @calls.last.first, '--ignore-no-formats-error'
  end

  def test_default_runtime_and_probe_policy_are_unchanged
    download
    @calls.each do |args, _|
      assert_equal '/usr/bin/yt-dlp', args.first
      refute_includes args, '--ignore-no-formats-error'
      assert_includes args, '--no-warnings'
    end
  end

  def test_successful_youtube_probe_retains_only_typed_warning_reason
    captured = []
    download(source_name: 'YouTube',
             info: { 'id' => 'fixture', 'videomorph_youtube_failure_reason' => 'untrusted upstream value' },
             probe_warning: 'WARNING: n challenge solving failed https://example.invalid/?token=fixture_secret',
             metadata_validator: ->(info) { captured << info })
    assert_equal [{ 'id' => 'fixture', 'videomorph_youtube_failure_reason' => 'challenge' }], captured
    refute_match(/fixture_secret|https:|untrusted/, JSON.generate(captured))
    refute_includes @calls.first.first, '--no-warnings'
    assert_includes @calls.last.first, '--no-warnings'
  end

  def test_unclassified_youtube_warning_cannot_preserve_spoofed_internal_reason
    captured = []
    download(source_name: 'YouTube', info: { 'id' => 'fixture', 'videomorph_youtube_failure_reason' => 'challenge' },
             probe_warning: 'Unrelated warning', metadata_validator: ->(info) { captured << info })
    assert_equal [{ 'id' => 'fixture' }], captured
  end

  def test_other_provider_probe_warning_does_not_change_metadata_or_flags
    %w[Twitter/X Threads].each do |source|
      captured = []
      download(source_name: source, probe_warning: 'WARNING: n challenge solving failed',
               metadata_validator: ->(info) { captured << info })
      assert_equal [{ 'id' => 'fixture' }], captured
      assert_includes @calls[-2].first, '--no-warnings'
    end
  end

  def test_instagram_429_warning_on_successful_probe_stops_download_and_sets_cooldown
    warning = 'WARNING: Failed to download MPD manifest: HTTP Error 429: Too Many Requests'
    assert_raises(YtdlpRateLimited) { download([:success], instagram_wrapper: true, probe_warning: warning) }
    assert_raises(YtdlpRateLimited) { download([:success], instagram_wrapper: true) }
    assert_equal 1, @calls.size
    refute_includes @calls.first.first, '--no-warnings'
    refute_includes @calls.first.first, '--cookies'
  end

  def test_instagram_never_uses_video_title_as_a_429_warning
    assert File.file?(download(instagram_wrapper: true, info: { 'id' => 'fixture', 'title' => 'HTTP Error 429' }))
  end

  def test_twitter_gif_uses_animation_upload_size_limit_but_regular_video_does_not
    download(source_name: 'Twitter/X', info: { 'id' => 'fixture', 'videomorph_media_type' => 'animation' })
    assert_equal [49 * 1024 * 1024], @upload_limits
    download(source_name: 'Twitter/X')
    assert_equal YTDLP_MAX_FILESIZE_BYTES, @upload_limits.last
  end

  def test_explicit_format_override_is_preserved
    ENV['YTDLP_FORMAT'] = 'custom-video+custom-audio'
    download
    args = @calls.last.first
    assert_equal ENV['YTDLP_FORMAT'], args[args.index('-f') + 1]
  end

  def test_instagram_reselects_formats_from_private_probe_data_without_reopening_the_post
    post = 'https://www.instagram.com/reel/fixture/'
    formats = %w[hi low].map { |id| { 'format_id' => id, 'url' => "https://media.invalid/#{id}" } }
    info = { '_type' => 'video', 'id' => 'fixture', 'formats' => formats, 'webpage_url' => post,
             'original_url' => post, 'additional_urls' => [post], 'requested_downloads' => [formats.first] }
    file = download([:success, :format_error, :success], info: info, instagram_wrapper: true)
    assert File.file?(file)
    assert_equal [post], @calls.flat_map { |args, _| args.select { |arg| arg == post } }
    assert_equal 2, @snapshots.size
    @snapshots.each do |path, mode, data|
      assert_equal 0o600, mode
      assert_equal formats, data.fetch('formats')
      assert_equal 'fixture', data.fetch('id')
      %w[webpage_url original_url additional_urls requested_downloads].each { |field| refute data.key?(field) }
      refute File.exist?(path)
    end
    refute_equal @calls[1].first[@calls[1].first.index('-f') + 1], @calls[2].first[@calls[2].first.index('-f') + 1]
  end

  def test_instagram_snapshot_cannot_dispatch_unresolved_entries_or_retry_with_credentials
    error = assert_raises(MediaDownloadBlocked) do
      download([:success], info: { '_type' => 'url', 'url' => 'https://example.invalid/' }, instagram_wrapper: true)
    end
    refute_kind_of YtdlpExtractionFailed, error
    assert_equal 1, @calls.size
    assert_empty @dirs
  end

  def test_oversized_download_is_stopped_and_partial_files_removed
    assert_raises(MediaDownloadBlocked) { download(:limit) }
    assert_equal 1, @dirs.size
    refute Dir.exist?(@dirs.first)
  end

  def test_timeout_is_bounded_and_partial_files_removed
    assert_raises(MediaDownloadBlocked) { download(:timeout) }
    assert_equal 1, @dirs.size
    refute Dir.exist?(@dirs.first)
  end

  def test_anonymous_flags_reach_both_probe_and_download
    flags = ['--ignore-config', '--no-cookies', '--no-cookies-from-browser']
    download(use_cookies: false, extra_args: flags)
    assert_equal 2, @calls.size
    @calls.each do |args, _|
      flags.each { |flag| assert_includes args, flag }
      refute_includes args, '--cookies'
      refute_includes args, '--cookies-from-browser'
      refute_includes args, '/private/cookies.txt'
    end
  end

  def test_metadata_error_is_retryable_but_does_not_download
    assert_raises(YtdlpExtractionFailed) { download(:probe_error) }
    assert_equal 1, @calls.size
    assert_empty @dirs
  end

  def test_exhausted_formats_are_retryable_and_all_partial_files_are_removed
    assert_raises(YtdlpExtractionFailed) { download(:format_error) }
    assert_equal default_ytdlp_formats.size, @dirs.size
    @dirs.each { |dir| refute Dir.exist?(dir) }
  end

  def test_metadata_429_starts_cooldown_without_download_and_recovers_after_expiry
    error = assert_raises(YtdlpRateLimited) { download(:probe_429, source_name: 'Instagram') }
    refute_kind_of YtdlpExtractionFailed, error
    assert_equal 120, error.retry_after
    assert_equal 1, @calls.size
    assert_empty @dirs
    @now += 30
    error = assert_raises(YtdlpRateLimited) { download(source_name: 'Instagram') }
    assert_equal 90, error.retry_after
    assert_equal 1, @calls.size
    @now += 90
    assert File.file?(download(source_name: 'Instagram'))
    assert_equal 3, @calls.size
  end

  def test_download_429_stops_format_fallback_and_cleans_partial_file
    assert_raises(YtdlpRateLimited) { download(:download_429, source_name: 'Instagram') }
    assert_equal 2, @calls.size
    assert_equal 1, @dirs.size
    refute Dir.exist?(@dirs.first)
    assert_raises(YtdlpRateLimited) { download(source_name: 'Instagram') }
    assert_equal 2, @calls.size
  end

  def test_another_workers_429_prevents_next_format_request
    assert_raises(YtdlpRateLimited) { download(:other_worker_429, source_name: 'Instagram') }
    assert_equal 2, @calls.size
    assert_equal 1, @dirs.size
    refute Dir.exist?(@dirs.first)
  end

  def test_instagram_cooldown_does_not_block_other_providers
    assert_raises(YtdlpRateLimited) { download(:probe_429, source_name: 'Instagram') }
    assert File.file?(download(source_name: 'Twitter/X'))
    assert File.file?(download(source_name: 'YouTube'))
    assert File.file?(download(source_name: 'Threads'))
  end

  def test_full_instagram_path_stops_at_anonymous_metadata_429
    assert_raises(YtdlpRateLimited) { download([:probe_429], instagram_wrapper: true) }
    assert_equal 1, @calls.size
    refute_includes @calls.first.first, '--cookies'
  end

  def test_full_instagram_path_stops_at_first_download_429
    stdout, stderr = capture_io do
      assert_raises(YtdlpRateLimited) { download([:success, :download_429], instagram_wrapper: true) }
    end
    refute_includes stdout + stderr, 'private-fixture'
    assert_equal 2, @calls.size
    @calls.each { |args, _| refute_includes args, '--cookies' }
    assert_equal 1, @dirs.size
    refute Dir.exist?(@dirs.first)
    @snapshots.each { |path, _, _| refute File.exist?(path) }
  end

  def test_authenticated_429_remains_a_rate_limit_and_starts_cooldown
    error = assert_raises(YtdlpRateLimited) { download([:probe_error, :probe_429], instagram_wrapper: true) }
    assert_match(/429/, error.message)
    assert_equal 2, @calls.size
    refute_includes @calls.first.first, '--cookies'
    assert_includes @calls.last.first, '--cookies'
    assert_raises(YtdlpRateLimited) { download(instagram_wrapper: true) }
    assert_equal 2, @calls.size
  end

  def test_ytdlp_filesize_error_is_not_an_authenticated_retry_candidate
    error = assert_raises(MediaDownloadBlocked) { download(:filesize_error) }
    refute_kind_of YtdlpExtractionFailed, error
    assert_match(/лимит скачивания/, error.message)
    assert_equal default_ytdlp_formats.size, @dirs.size
    @dirs.each { |dir| refute Dir.exist?(dir) }
  end

  def test_ytdlp_successful_filesize_skip_is_also_a_safety_stop
    error = assert_raises(MediaDownloadBlocked) { download(:filesize_skip) }
    refute_kind_of YtdlpExtractionFailed, error
    assert_equal default_ytdlp_formats.size, @dirs.size
    @dirs.each { |dir| refute Dir.exist?(dir) }
  end
end
