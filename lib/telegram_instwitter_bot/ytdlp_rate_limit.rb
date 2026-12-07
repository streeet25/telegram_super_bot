# frozen_string_literal: true

require 'thread'
require_relative 'media_errors'

# Shared by media workers. Do not sleep in a worker or automatically replay a
# user's download/publication. Requests already in flight may still complete.
class YtdlpRateLimiter
  def initialize(source_name, cooldown_seconds: 120, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
    @source_name = source_name
    @cooldown_seconds = cooldown_seconds
    @clock = clock
    @mutex = Mutex.new
    @blocked_until = 0
  end

  def check!
    remaining = @mutex.synchronize { remaining_seconds }
    raise YtdlpRateLimited.new(@source_name, retry_after: remaining, already_paused: true) if remaining.positive?
  end

  def reject_if_limited!(error_output)
    # Require an explicit HTTP status, not a video title containing "429".
    return unless error_output.to_s.match?(/\bHTTP(?:\s*Error|\s+status(?:\s+code)?)?\s*[:=]?\s*429\b|\b429\s*[:-]\s*Too Many Requests\b/i)

    remaining = @mutex.synchronize do
      @blocked_until = [@blocked_until, @clock.call + @cooldown_seconds].max
      remaining_seconds
    end
    puts "yt-dlp rate limit: #{@source_name}, cooldown #{remaining}s"
    raise YtdlpRateLimited.new(@source_name, retry_after: remaining)
  end

  private

  def remaining_seconds
    [(@blocked_until - @clock.call).ceil, 0].max
  end
end

INSTAGRAM_YTDLP_RATE_LIMITER = YtdlpRateLimiter.new('Instagram')

def ytdlp_rate_limiter(source_name)
  INSTAGRAM_YTDLP_RATE_LIMITER if source_name == 'Instagram'
end
