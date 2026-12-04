# frozen_string_literal: true

require 'uri'
require_relative 'media_errors'

YOUTUBE_VIDEO_MAX_DURATION_SECONDS = 300

def youtube_video_reference(link)
  uri = URI.parse(link.to_s)
  return nil unless %w[http https].include?(uri.scheme) && !uri.userinfo && [80, 443].include?(uri.port)

  host = uri.host.to_s.downcase
  shorts = false
  id = if %w[youtu.be www.youtu.be].include?(host)
         uri.path[%r{\A/([A-Za-z0-9_-]+)/?\z}, 1]
       elsif %w[youtube.com www.youtube.com m.youtube.com music.youtube.com].include?(host)
         if uri.path == '/watch'
           ids = URI.decode_www_form(uri.query.to_s).select { |key, _| key == 'v' }.map(&:last).uniq
           ids.first if ids.one?
         elsif (match = uri.path.match(%r{\A/(shorts|embed|live)/([A-Za-z0-9_-]+)/?\z}))
           shorts = match[1] == 'shorts'
           match[2]
         end
       end
  return nil unless id && id.match?(/\A[A-Za-z0-9_-]+\z/)

  { id: id, shorts: shorts, url: "https://www.youtube.com/watch?v=#{id}" }
rescue URI::InvalidURIError, ArgumentError
  nil
end

def validate_youtube_duration!(value)
  duration = Float(value) rescue nil
  unless duration && duration.finite? && duration.positive?
    raise MediaDownloadBlocked, 'Не удалось проверить длительность YouTube-видео. Скачиваю только ролики до 5 минут.'
  end
  if duration > YOUTUBE_VIDEO_MAX_DURATION_SECONDS
    raise MediaDownloadBlocked, 'YouTube-видео длиннее 5 минут — пропускаю. Пришли ролик до 5 минут включительно.'
  end
end

def validate_youtube_metadata!(info)
  duration = Float(info['duration']) rescue nil
  # A confirmed overlong clip takes precedence over all extraction warnings.
  # Unknown duration must still fail closed, but not hide a known access/live cause.
  validate_youtube_duration!(duration) if duration && duration.finite? && duration.positive?
  if live_media_info?(info)
    raise MediaDownloadBlocked, 'Трансляции и live-видео YouTube не скачиваю, включая записи трансляций.'
  end

  # --ignore-no-formats-error also returns storyboard/audio-only metadata. Those
  # are useful for the duration gate but must never reach the download stage.
  candidates = Array(info['formats'])
  candidates = [info] if candidates.empty?
  playable = candidates.any? do |format|
    codec = format['vcodec'].to_s
    !codec.empty? && codec != 'none' &&
      !%w[mhtml html].include?(format['ext'].to_s) &&
      format['protocol'].to_s != 'mhtml' && !format['url'].to_s.empty?
  end
  reason = info['videomorph_youtube_failure_reason']
  if !playable && %w[authentication unavailable rate_limited challenge].include?(reason)
    raise MediaDownloadBlocked, ytdlp_youtube_failure_message('', reason: reason)
  end
  validate_youtube_duration!(duration)
  unless playable
    raise MediaDownloadBlocked, ytdlp_youtube_failure_message('', reason: :formats_unavailable)
  end
end

def download_youtube_video(link)
  reference = youtube_video_reference(link)
  raise MediaDownloadBlocked, 'Пришли ссылку на отдельное YouTube-видео, не на канал или плейлист.' unless reference

  executable = find_executable('yt-dlp-youtube') || find_executable('yt-dlp')
  path = download_video_with_ytdlp(
    reference[:url], 'yt_video_', require_success: true, source_name: 'YouTube',
    ytdlp_executable: executable, probe_extra_args: ['--ignore-no-formats-error'],
    metadata_validator: method(:validate_youtube_metadata!)
  )
  # Do not trust rounded upload metadata or a stale extractor duration.
  validate_youtube_duration!(probe_media_streams(path)&.dig('format', 'duration'))
  path
rescue => error
  cleanup_media_path(path) if path
  if error.is_a?(MediaWithoutVideo)
    # Unlike a text-only tweet, an explicit YouTube link must not fail silently.
    raise MediaDownloadBlocked, 'YouTube не отдал видео: оно недоступно или нет подходящего видеоформата.'
  end
  raise
end
