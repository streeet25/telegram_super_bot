# frozen_string_literal: true

class MediaDownloadBlocked < StandardError; end
class MediaWithoutVideo < StandardError; end

# A provider cooldown is a safety stop, not an authentication retry candidate.
class YtdlpRateLimited < MediaDownloadBlocked
  attr_reader :retry_after

  def initialize(source_name, retry_after:)
    @retry_after = retry_after
    super("#{source_name} временно ограничил запросы с сервера (429). " \
          "Пауза #{retry_after} сек. Пришли ссылку ещё раз после паузы.")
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
