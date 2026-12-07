# frozen_string_literal: true

require_relative 'media_errors'
require_relative 'ytdlp_rate_limit'
require 'tempfile'

def find_executable(executable_name)
  ENV["PATH"].split(File::PATH_SEPARATOR).each do |dir|
    path = File.join(dir, executable_name)
    return path if File.file?(path) && File.executable?(path)
  end
  nil
end

def telegram_video_filter(max_height: nil)
  filters = [
    "scale=trunc(iw*sar/2)*2:trunc(ih/2)*2",
    "setsar=1"
  ]
  if max_height
    filters << "scale=-2:min(ih\\,#{max_height})"
    filters << "setsar=1"
  end
  filters.join(",")
end

def transcode_video_for_telegram(input_path, output_path, ffmpeg_path, crf:, max_height: nil)
  cmd = [
    ffmpeg_path,
    "-y",
    "-i", input_path,
    "-map", "0:v:0",
    "-map", "0:a?",
    "-vf", telegram_video_filter(max_height: max_height),
    "-map_metadata", "-1",
    "-c:v", "libx264",
    "-preset", "veryfast",
    "-crf", crf.to_s,
    "-pix_fmt", "yuv420p",
    "-c:a", "aac",
    "-b:a", "128k",
    "-movflags", "+faststart",
    output_path
  ]

  run_command_with_limits(*cmd, timeout_seconds: FFMPEG_TIMEOUT_SECONDS)
end

def probe_media_streams(video_path)
  ffprobe_path = find_executable("ffprobe")
  return nil unless ffprobe_path

  result = run_command_with_limits(
    ffprobe_path,
    "-v", "error",
    "-show_entries", "stream=index,codec_type,codec_name,pix_fmt,width,height:format=format_name,duration",
    "-of", "json",
    video_path,
    timeout_seconds: 10
  )
  return nil unless result.status&.success?

  JSON.parse(result.stdout)
rescue JSON::ParserError => e
  puts "ffprobe stream parse error: #{e.message}"
  nil
end

def telegram_ready_mp4?(input_path)
  return false unless File.extname(input_path).downcase == ".mp4"

  data = probe_media_streams(input_path)
  return false unless data

  format_names = data.dig("format", "format_name").to_s.split(",")
  streams = data.fetch("streams", [])
  video_stream = streams.find { |stream| stream["codec_type"] == "video" }
  audio_streams = streams.select { |stream| stream["codec_type"] == "audio" }
  return false unless video_stream
  return false unless format_names.include?("mp4")

  width = video_stream["width"].to_i
  height = video_stream["height"].to_i
  video_codec = video_stream["codec_name"].to_s
  pixel_format = video_stream["pix_fmt"].to_s
  audio_codecs = audio_streams.map { |stream| stream["codec_name"].to_s }

  width.positive? &&
    height.positive? &&
    width.even? &&
    height.even? &&
    video_codec == "h264" &&
    pixel_format == "yuv420p" &&
    audio_codecs.all? { |codec| codec == "aac" }
end

def prepare_video_for_telegram(input_path, max_filesize_bytes)
  return input_path unless input_path && File.exist?(input_path)

  original_fits = max_filesize_bytes.nil? || File.size(input_path) <= max_filesize_bytes
  if original_fits && telegram_ready_mp4?(input_path)
    puts "video already Telegram-ready; sending original without ffmpeg transcode."
    return input_path
  end

  ffmpeg_path = find_executable("ffmpeg")
  unless ffmpeg_path
    puts "ffmpeg not found; sending original video without Telegram normalization." if original_fits
    puts "ffmpeg not found; cannot reduce video size." unless original_fits
    return original_fits ? input_path : nil
  end

  base_dir = File.dirname(input_path)
  base_name = File.basename(input_path, ".*")
  steps = [
    { suffix: "telegram", crf: 23, height: nil },
    { suffix: "720p_crf28", crf: 28, height: 720 },
    { suffix: "720p_crf30", crf: 30, height: 720 },
    { suffix: "480p_crf30", crf: 30, height: 480 },
    { suffix: "480p_crf32", crf: 32, height: 480 },
    { suffix: "360p_crf32", crf: 32, height: 360 }
  ]
  transcode_failed = false

  steps.each do |step|
    output_path = File.join(base_dir, "#{base_name}_#{step[:suffix]}.mp4")
    result = transcode_video_for_telegram(
      input_path,
      output_path,
      ffmpeg_path,
      crf: step[:crf],
      max_height: step[:height]
    )

    if result.timed_out
      label = step[:height] ? "#{step[:height]}p" : "normalization"
      puts "ffmpeg timeout after #{FFMPEG_TIMEOUT_SECONDS}s (#{label})"
      File.delete(output_path) if File.exist?(output_path)
      transcode_failed = true
      next
    end

    unless result.status&.success?
      label = step[:height] ? "#{step[:height]}p" : "normalization"
      error_output = command_error_output(result)
      puts "ffmpeg error (#{label}): #{error_output}" unless error_output.empty?
      File.delete(output_path) if File.exist?(output_path)
      transcode_failed = true
      next
    end

    if max_filesize_bytes.nil? || File.size(output_path) <= max_filesize_bytes
      File.delete(input_path) if File.exist?(input_path)
      return output_path
    end

    File.delete(output_path) if File.exist?(output_path)
  end

  if original_fits
    message = transcode_failed ? "could not normalize" : "normalized copy exceeded size limit"
    puts "ffmpeg #{message}; sending original video."
    return input_path
  end

  nil
end

def transcode_video_to_fit(input_path, max_filesize_bytes)
  prepare_video_for_telegram(input_path, max_filesize_bytes)
end

def bytes_to_megabytes(bytes)
  (bytes.to_f / 1024 / 1024).round(1)
end

def download_filesize_limit_bytes
  YTDLP_MAX_DOWNLOAD_FILESIZE_BYTES
end

def download_dir_limit_bytes
  return nil unless YTDLP_MAX_DOWNLOAD_FILESIZE_BYTES

  multiplier = find_executable("ffmpeg") ? DOWNLOAD_DIR_LIMIT_MULTIPLIER : 1
  YTDLP_MAX_DOWNLOAD_FILESIZE_BYTES * multiplier
end

def download_filesize_limit_arg
  limit_bytes = download_filesize_limit_bytes
  return nil unless limit_bytes

  "#{(limit_bytes.to_f / 1024 / 1024).ceil}M"
end

def video_upload_metadata(video_path)
  ffprobe_path = find_executable("ffprobe")
  return {} unless ffprobe_path

  result = run_command_with_limits(
    ffprobe_path,
    "-v", "error",
    "-select_streams", "v:0",
    "-show_entries", "stream=width,height:format=duration",
    "-of", "json",
    video_path,
    timeout_seconds: 10
  )
  return {} unless result.status&.success?

  data = JSON.parse(result.stdout)
  stream = data.fetch("streams", []).first || {}
  format = data["format"] || {}
  metadata = {}

  width = stream["width"].to_i
  height = stream["height"].to_i
  duration = format["duration"].to_f
  metadata[:width] = width if width.positive?
  metadata[:height] = height if height.positive?
  metadata[:duration] = duration.round if duration.positive?
  metadata
rescue JSON::ParserError => e
  puts "ffprobe metadata parse error: #{e.message}"
  {}
end

def ytdlp_cookie_args
  cookies_file = ENV["YTDLP_COOKIES_FILE"]
  cookies_file = nil if cookies_file && cookies_file.strip.empty?
  cookies_browser = ENV["YTDLP_COOKIES_FROM_BROWSER"]
  cookies_browser = nil if cookies_browser && cookies_browser.strip.empty?

  if cookies_file
    ["--cookies", cookies_file]
  elsif cookies_browser
    ["--cookies-from-browser", cookies_browser]
  else
    []
  end
end

def ytdlp_network_args(source_name = nil)
  # For Instagram, don't retry a rate-limited segment or skip it and report
  # a partial video as successful. Let the shared limiter see the first error.
  fragments = source_name == 'Instagram' ? ['--fragment-retries', '0', '--abort-on-unavailable-fragments'] : ['--fragment-retries', '1']
  [
    "--socket-timeout", YTDLP_SOCKET_TIMEOUT_SECONDS.to_s,
    "--retries", "1",
    *fragments
  ]
end

def parse_ytdlp_json(stdout)
  json_line = stdout.to_s.lines.reverse.map(&:strip).find { |line| line.start_with?("{") }
  return nil unless json_line

  JSON.parse(json_line)
rescue JSON::ParserError
  # The parser exception can contain signed URLs or headers from the probe.
  puts 'yt-dlp metadata parse error: invalid JSON'
  nil
end

def ytdlp_auth_failure?(error_output)
  error_output.match?(/cookies|login|sign in|auth|unauthorized|forbidden|page needs to be reloaded|HTTP Error (?:401|403)/i)
end

def ytdlp_no_video?(error_output)
  error_output.match?(
    /no video (?:could be found|formats found)|(?:does not contain|contains no|has no|there is no)\s+(?:a\s+)?video|video\s+(?:not found|is unavailable)/i
  )
end

def ytdlp_failure_reason(error_output, source_name:)
  return unless source_name == 'Instagram'

  :audience_restricted if error_output.match?(/(?:isn.t available to everyone|unavailable for certain audiences|can.t be seen by certain audiences|sensitive content preferences|content may be inappropriate)/i)
end

def ytdlp_filesize_failure?(error_output)
  error_output.to_s.match?(/File is larger than max-filesize|larger than max-filesize|maximum file size/i)
end

def ytdlp_youtube_failure_reason(error_output)
  output = error_output.to_s
  # Missing GVS PO tokens produce a hypothetical warning, not an observed 403.
  # Remove only that conditional phrase; any actual access error still counts.
  access_output = output.gsub(/\bmay yield HTTP Error 403\b/i, '')
  if output.match?(/HTTP Error 429|Too Many Requests|rate-limited by YouTube/i)
    :rate_limited
  # A client warning merely mentioning cookies is not an authentication error.
  # Keep this narrower than the legacy helper used by other providers.
  elsif access_output.match?(/\bsign[ -]in\b|\blog[ -]in\b|\blogin required\b|\bauthentication (?:is )?required\b|\b(?:unauthorized|forbidden)\b|HTTP Error (?:401|403)|\bcookies?\b[^\n]*(?:expired|no longer valid|invalid)/i)
    :authentication
  elsif output.match?(/YouTube is requiring a captcha challenge before playback/i)
    :challenge
  elsif output.match?(/video (?:is )?unavailable|video not found|private video|has been removed|not available in your country/i)
    :unavailable
  elsif output.match?(/challenge solving failed|Error solving .*challenge|signature (?:extraction|solving) failed|nsig extraction failed|addOnDisposeCallback/i)
    :challenge
  elsif output.match?(/Requested format is not available|No video formats|Only images are available/i)
    :formats_unavailable
  end
end

def ytdlp_youtube_failure_message(error_output, reason: nil)
  case (reason || ytdlp_youtube_failure_reason(error_output)).to_s
  when 'rate_limited'
    'YouTube временно ограничил запросы с сервера. Попробуй позже.'
  when 'authentication'
    'YouTube требует вход или подтверждение доступа к ролику. Не удалось скачать его с текущей сессией.'
  when 'challenge'
    'Не удалось обработать проверку YouTube. Видео пока недоступно загрузчику; попробуй позже.'
  when 'formats_unavailable'
    'YouTube не отдал доступные видеоформаты для этого ролика. Попробуй позже.'
  when 'unavailable'
    'YouTube-видео недоступно для скачивания: проверь, что ролик открыт и доступен в регионе сервера.'
  else
    'Не удалось получить видео из YouTube. Сервис не отдал необходимые данные; попробуй позже.'
  end
end

def ytdlp_metadata_failure_message(error_output, source_name:)
  if source_name == 'YouTube'
    ytdlp_youtube_failure_message(error_output)
  elsif ytdlp_failure_reason(error_output, source_name: source_name) == :audience_restricted
    'Instagram ограничил доступ к этому ролику для части аудитории. Не удалось скачать видео с доступными настройками доступа.'
  elsif source_name == 'Threads'
    'Не удалось прочитать пост Threads. Он может быть закрыт, удалён или временно недоступен. Попробуй прямую ссылку вида threads.com/@имя/post/код.'
  elsif ytdlp_auth_failure?(error_output)
    "Не удалось получить видео из #{source_name}: похоже, нужны актуальные cookies для yt-dlp."
  else
    "Не удалось получить метаданные видео через yt-dlp. Проверь версию yt-dlp и лог ошибки."
  end
end

def ytdlp_download_failure_message(error_output, source_name:)
  if source_name == 'YouTube' && !ytdlp_filesize_failure?(error_output)
    ytdlp_youtube_failure_message(error_output)
  elsif ytdlp_failure_reason(error_output, source_name: source_name) == :audience_restricted
    ytdlp_metadata_failure_message(error_output, source_name: source_name)
  elsif ytdlp_auth_failure?(error_output)
    if source_name == 'Threads'
      'Threads временно не отдаёт видео. Попробуй позже; доступны только публичные посты.'
    else
      "Не удалось скачать видео из #{source_name}: похоже, нужны актуальные cookies для yt-dlp."
    end
  elsif ytdlp_filesize_failure?(error_output)
    "Видео не удалось уложить в лимит скачивания. Попробуй ссылку на более короткое видео или увеличь YTDLP_MAX_FILESIZE_MB."
  else
    "yt-dlp не смог скачать подходящий формат видео. Проверь свежесть yt-dlp и лог ошибки."
  end
end

def ytdlp_log_error(error_output, source_name)
  case source_name
  when 'YouTube' then "YouTube: #{ytdlp_youtube_failure_reason(error_output) || :unknown}"
  when 'Instagram'
    # Download errors may include signed CDN URLs; keep the status, not the URL.
    status = error_output[/\bHTTP(?:\s*Error|\s+status(?:\s+code)?)?\s*[:=]?\s*([45]\d\d)\b/i, 1]
    return "Instagram: HTTP #{status}" if status

    "Instagram: #{ytdlp_failure_reason(error_output, source_name: source_name) || :extraction_failed}"
  else error_output
  end
end

def probe_ytdlp_media_info(ytdlp_path, post_url, cookie_args, require_success: false, source_name: "этого источника", extra_args: [])
  ytdlp_rate_limiter(source_name)&.check!
  cmd = [
    ytdlp_path,
    "--no-playlist",
    # A post can expose several media entries (including a quoted post). Keep the
    # extractor's first entry instead of later choosing a downloaded file by name.
    "--playlist-items", "1",
    # Both providers can exit successfully while reporting an inaccessible
    # manifest on stderr. Keep warnings for classification, never for display.
    *(%w[YouTube Instagram].include?(source_name) ? [] : ['--no-warnings']),
    "--no-progress",
    "--dump-json",
    "--skip-download",
    *extra_args,
    *ytdlp_network_args(source_name),
    *cookie_args,
    post_url
  ]

  result = run_command_with_limits(*cmd, timeout_seconds: YTDLP_PROBE_TIMEOUT_SECONDS)
  # A CDN manifest can return 429 even if the extractor emits fallback JSON.
  # Inspect stderr, not the JSON/title; don't misclassify this as "no video".
  ytdlp_rate_limiter(source_name)&.reject_if_limited!(result.stderr) if result.status&.success?
  if result.timed_out
    raise MediaDownloadBlocked, "Ссылка слишком долго отдает метаданные. Пропускаю, чтобы не подвесить бота."
  end

  unless result.status&.success?
    error_output = command_error_output(result)
    unless error_output.empty?
      puts "yt-dlp metadata error: #{ytdlp_log_error(error_output, source_name)}"
    end
    ytdlp_rate_limiter(source_name)&.reject_if_limited!(error_output)
    if source_name != 'YouTube' && ytdlp_no_video?(error_output)
      raise MediaWithoutVideo, "Пост без видео, пропускаю."
    end
    if require_success
      raise YtdlpExtractionFailed.new(
        ytdlp_metadata_failure_message(error_output, source_name: source_name),
        reason: ytdlp_failure_reason(error_output, source_name: source_name)
      )
    end

    return nil
  end

  info = parse_ytdlp_json(result.stdout)
  if info && source_name == 'YouTube'
    # Never forward raw stderr (which may contain signed URLs/account details),
    # and do not trust an upstream field using our reserved internal name.
    info.delete('videomorph_youtube_failure_reason')
    reason = ytdlp_youtube_failure_reason(result.stderr)
    info['videomorph_youtube_failure_reason'] = reason.to_s if reason
  end
  info
end

def live_media_info?(info)
  live_status = info["live_status"].to_s.downcase
  return true if info["is_live"] == true
  return true if %w[is_live is_upcoming was_live post_live].include?(live_status)

  live_status.include?("live") && live_status != "not_live"
end

def media_filesize_bytes(info)
  [info["filesize"], info["filesize_approx"]].compact.map(&:to_i).max
end

def ytdlp_media_info_has_video?(info)
  formats = Array(info["formats"])
  vcodec = info["vcodec"].to_s
  return false if !vcodec.empty? && vcodec == "none"
  return true if !vcodec.empty?
  return true if formats.empty?

  formats.any? do |format|
    format_vcodec = format["vcodec"].to_s
    !format_vcodec.empty? && format_vcodec != "none"
  end
end

def validate_ytdlp_media_info!(info)
  return unless info

  raise MediaWithoutVideo, "Пост без видео, пропускаю." unless ytdlp_media_info_has_video?(info)

  if live_media_info?(info)
    raise MediaDownloadBlocked, "Трансляции и live-видео не скачиваю, чтобы не перегружать сервер."
  end

  duration = info["duration"].to_f
  if YTDLP_MAX_DURATION_SECONDS.positive? && duration.positive? && duration > YTDLP_MAX_DURATION_SECONDS
    minutes = (YTDLP_MAX_DURATION_SECONDS / 60.0).round(1)
    raise MediaDownloadBlocked, "Видео длиннее лимита #{minutes} мин., пропускаю."
  end

  filesize = media_filesize_bytes(info)
  return unless YTDLP_MAX_DOWNLOAD_FILESIZE_BYTES && filesize && filesize > YTDLP_MAX_DOWNLOAD_FILESIZE_BYTES

  message = "yt-dlp metadata size #{bytes_to_megabytes(filesize)} MB exceeds download limit " \
    "#{YTDLP_MAX_DOWNLOAD_FILESIZE_MB} MB"
  message += "; upload limit is #{YTDLP_MAX_FILESIZE_MB} MB" if YTDLP_MAX_FILESIZE_BYTES
  puts message
end

def ytdlp_video_format(max_height: nil)
  height = max_height ? "[height<=#{max_height}]" : ''
  # `best` normally selects a pre-muxed video+audio file. Some sites offer only
  # separate tracks. Merge those before falling back to genuinely silent video.
  # Exclude audio-only files even when yt-dlp relaxes `best` for incomplete formats.
  [
    "best#{height}[ext=mp4][vcodec!=none]",
    "bestvideo#{height}[ext=mp4]+bestaudio[ext=m4a]",
    "best#{height}[vcodec!=none]",
    "bestvideo#{height}+bestaudio",
    "bestvideo#{height}"
  ].join('/')
end

def default_ytdlp_formats
  [720, 480, 360, nil].map { |height| ytdlp_video_format(max_height: height) }
end

def instagram_ytdlp_formats
  best_mp4 = ytdlp_video_format
  [best_mp4, *default_ytdlp_formats.reject { |format| format == best_mp4 }]
end

def each_ytdlp_download_format(formats, source_name:, post_url:, media_info:)
  unless source_name == 'Instagram'
    formats.each { |format| yield format, [post_url] }
    return
  end

  unless media_info.fetch('_type', 'video') == 'video'
    raise MediaDownloadBlocked, 'Instagram не вернул данные самого видео.'
  end

  # --load-info-json normally reopens webpage_url after a download error.
  # Keep only the resolved video, not page fallbacks, follow-up URLs or the
  # probe's format selection. yt-dlp can now reselect from the original formats.
  discard = %w[webpage_url original_url additional_urls requested_downloads requested_formats]
  snapshot = media_info.reject { |key, _| discard.include?(key) }
  # May contain signed URLs/headers: 0600, outside the directory of sendable
  # files, unlinked even on an exception or a return from inside the block.
  Tempfile.create(['ig-video-info-', '.json']) do |file|
    file.write(JSON.generate(snapshot))
    file.flush
    formats.each { |format| yield format, ['--load-info-json', file.path] }
  end
end

def download_video_with_ytdlp(
  post_url,
  tmp_prefix,
  require_success: false,
  source_name: "этого источника",
  format_candidates: nil,
  extra_args: [],
  probe_extra_args: [],
  metadata_validator: nil,
  ytdlp_executable: nil,
  use_cookies: true
)
  ytdlp_rate_limiter(source_name)&.check!
  ytdlp_path = ytdlp_executable || find_executable("yt-dlp")
  unless ytdlp_path
    raise MediaDownloadBlocked, "yt-dlp не найден в PATH, поэтому видео скачать нельзя." if require_success

    return nil
  end

  cookie_args = use_cookies ? ytdlp_cookie_args : []
  media_info = probe_ytdlp_media_info(
    ytdlp_path,
    post_url,
    cookie_args,
    require_success: require_success,
    source_name: source_name,
    extra_args: [*extra_args, *probe_extra_args]
  )
  unless media_info
    if require_success
      message = source_name == 'YouTube' ? ytdlp_youtube_failure_message('') : "Не удалось получить метаданные видео через yt-dlp."
      raise YtdlpExtractionFailed, message
    end

    return nil
  end

  # YouTube can expose duration even when format extraction fails. Its stricter
  # duration gate must run before the shared no-video/global-duration checks.
  metadata_validator.call(media_info) if metadata_validator
  validate_ytdlp_media_info!(media_info)
  yield media_info if block_given?
  upload_limit = YTDLP_MAX_FILESIZE_BYTES
  if source_name == 'Twitter/X' && media_info['videomorph_media_type'] == 'animation'
    # sendAnimation's cloud Bot API limit is 50 MB; leave room below it even
    # when the configured video limit is larger or disabled.
    upload_limit = [upload_limit, 49 * 1024 * 1024].compact.min
  end

  configured_format = ENV["YTDLP_FORMAT"].to_s.strip
  format_candidates =
    if configured_format.empty?
      format_candidates || default_ytdlp_formats
    else
      [configured_format]
    end
  filesize_limit_arg = download_filesize_limit_arg
  max_dir_bytes = download_dir_limit_bytes
  last_error_output = nil
  download_limit_hit = false

  each_ytdlp_download_format(format_candidates, source_name: source_name, post_url: post_url, media_info: media_info) do |format, input|
    # Another media worker may have encountered 429 since our metadata probe.
    ytdlp_rate_limiter(source_name)&.check!
    tmp_dir = Dir.mktmpdir(tmp_prefix)
    output_template = File.join(tmp_dir, "%(id)s.%(ext)s")
    cmd = [
      ytdlp_path,
      "--no-playlist",
      "--playlist-items", "1",
      "--no-warnings",
      "--no-progress",
      "--match-filter", "!is_live",
      "--concurrent-fragments", "1",
      "--merge-output-format", "mp4",
      *extra_args,
      *ytdlp_network_args(source_name),
      *(source_name == 'Instagram' ? ['--abort-on-error'] : []),
      "-f", format,
      "-o", output_template
    ]
    cmd.concat(["--max-filesize", filesize_limit_arg]) if filesize_limit_arg
    cmd.concat(cookie_args)
    cmd.concat(input)

    result = run_command_with_limits(
      *cmd,
      timeout_seconds: YTDLP_DOWNLOAD_TIMEOUT_SECONDS,
      watched_dir: tmp_dir,
      max_dir_bytes: max_dir_bytes
    )
    if result.timed_out
      FileUtils.remove_entry(tmp_dir) if Dir.exist?(tmp_dir)
      raise MediaDownloadBlocked, "Скачивание заняло больше #{YTDLP_DOWNLOAD_TIMEOUT_SECONDS} сек., пропускаю."
    end
    if result.limit_exceeded
      FileUtils.remove_entry(tmp_dir) if Dir.exist?(tmp_dir)
      raise MediaDownloadBlocked, "Файл стал слишком большим во время загрузки, пропускаю."
    end

    # yt-dlp can report --max-filesize as a successful skip with no output file.
    # Smaller formats may still fit, but never retry this safety stop with cookies.
    download_limit_hit ||= ytdlp_filesize_failure?(result.stdout) || ytdlp_filesize_failure?(result.stderr)

    unless result.status&.success?
      error_output = command_error_output(result)
      unless error_output.empty?
        puts "yt-dlp error (format #{format}): #{ytdlp_log_error(error_output, source_name)}"
      end
      FileUtils.remove_entry(tmp_dir) if Dir.exist?(tmp_dir)
      ytdlp_rate_limiter(source_name)&.reject_if_limited!(error_output)
      if ytdlp_no_video?(error_output)
        if source_name == 'YouTube'
          raise YtdlpExtractionFailed, ytdlp_youtube_failure_message(error_output)
        end
        raise MediaWithoutVideo, "Пост без видео, пропускаю."
      end
      last_error_output = error_output unless error_output.empty?
      next
    end

    candidates = Dir.glob(File.join(tmp_dir, "*")).select do |path|
      File.file?(path) && File.extname(path).downcase != ".part"
    end
    if candidates.empty?
      puts "yt-dlp did not produce a video file."
      last_error_output = "yt-dlp did not produce a video file."
      FileUtils.remove_entry(tmp_dir) if Dir.exist?(tmp_dir)
      next
    end

    selected = candidates.find { |path| File.extname(path).downcase == ".mp4" } || candidates.first
    adjusted = prepare_video_for_telegram(selected, upload_limit)
    if adjusted
      return adjusted
    end

    FileUtils.remove_entry(tmp_dir) if Dir.exist?(tmp_dir)
    raise MediaDownloadBlocked, "Видео не удалось уложить в лимит #{bytes_to_megabytes(upload_limit)} МБ, пропускаю."
  end

  if download_limit_hit
    raise MediaDownloadBlocked, ytdlp_download_failure_message('File is larger than max-filesize', source_name: source_name)
  end

  if require_success
    raise YtdlpExtractionFailed.new(
      ytdlp_download_failure_message(last_error_output.to_s, source_name: source_name),
      reason: ytdlp_failure_reason(last_error_output.to_s, source_name: source_name)
    )
  end

  nil
end

def download_instagram_video_with_ytdlp(post_url)
  return nil if ENABLE_INSTAGRAM_LEGACY_FETCH && !find_executable('yt-dlp')

  options = { require_success: true, source_name: 'Instagram', format_candidates: instagram_ytdlp_formats }
  begin
    # Ignore external configs too: otherwise a configured cookie file/browser
    # could silently authenticate what is meant to be a public-only attempt.
    return download_video_with_ytdlp(
      post_url, 'ig_video_', **options, use_cookies: false,
      extra_args: ['--ignore-config', '--no-cookies', '--no-cookies-from-browser']
    )
  rescue YtdlpExtractionFailed => error
    anonymous_error = error
  end

  if ytdlp_cookie_args.empty?
    return nil if ENABLE_INSTAGRAM_LEGACY_FETCH

    raise anonymous_error
  end

  puts 'Instagram anonymous extraction failed; retrying once with configured cookies.'
  begin
    download_video_with_ytdlp(
      post_url, 'ig_video_', **options, use_cookies: true, extra_args: ['--ignore-config']
    )
  rescue YtdlpExtractionFailed => authenticated_error
    return nil if ENABLE_INSTAGRAM_LEGACY_FETCH

    # Authenticated metadata can fail with a bare HTTP 400. Preserve the known
    # audience restriction instead of replacing it with a generic version hint.
    raise anonymous_error if anonymous_error.reason == :audience_restricted && authenticated_error.reason.nil?

    raise
  end
end

def download_instagram_video(post_url)
  video_path = download_instagram_video_with_ytdlp(post_url)
  return video_path if video_path

  puts "yt-dlp unavailable or failed; falling back to legacy Instagram fetch."
  legacy_path = download_instagram_video_legacy(post_url)
  prepare_video_for_telegram(legacy_path, YTDLP_MAX_FILESIZE_BYTES)
end
