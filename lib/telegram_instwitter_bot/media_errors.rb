# frozen_string_literal: true

class MediaDownloadBlocked < StandardError; end
class MediaWithoutVideo < StandardError; end

# A provider cooldown is a safety stop, not an authentication retry candidate.
class YtdlpRateLimited < MediaDownloadBlocked
  attr_reader :retry_after

  def initialize(source_name, retry_after:, already_paused: false)
    @retry_after = retry_after
    reason = already_paused ? "Бот ещё на паузе после ответа #{source_name} (429)." : "#{source_name} отклонил запрос: слишком много обращений (429)."
    super("#{reason} Пришли ссылку ещё раз не раньше чем через #{retry_after} сек. Ограничение может длиться дольше.")
  end
end

# Extraction/network failures may benefit from an authenticated retry. Safety
# limits and local failures remain MediaDownloadBlocked and must not be retried.
class YtdlpExtractionFailed < MediaDownloadBlocked
  attr_reader :reason

  def initialize(message, reason: nil)
    @reason = reason
    super(message)
  end
end
