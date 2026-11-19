# frozen_string_literal: true

require 'timeout'
require 'socket'
require 'thread'

VIDEO_FEED_START_MUTEX = Mutex.new

def video_feed_connect(target, api: nil)
  # Startup reads and publication use a dedicated bounded connection, never
  # the HTTP connection simultaneously used by polling or download replies.
  api ||= Telegram::Bot::Api.new(TOKEN)
  api.connection.options.timeout = 20
  api.connection.options.open_timeout = 5
  chat = api.get_chat(chat_id: target)
  raise VideoFeedError, 'Feed destination must be a channel' unless chat.type == 'channel'

  member = api.get_chat_member(chat_id: chat.id, user_id: api.get_me.id)
  unless member.status == 'administrator' && member.can_post_messages && member.can_delete_messages
    raise VideoFeedError, 'Feed bot needs publish and delete administrator permissions'
  end
  VideoFeed.new(path: 'video_feed.json', api: api, channel_id: chat.id, username: chat.username)
end

def video_feed_connection_retry_delay(error, attempt)
  data = error.respond_to?(:data) ? error.data : nil
  response = error.respond_to?(:response) ? error.response : nil
  data = {} unless data.is_a?(Hash)
  response = {} unless response.is_a?(Hash)
  code = (data['error_code'] || data[:error_code] || response[:status] || response['status']).to_i
  network_error = error.is_a?(Timeout::Error) || error.is_a?(SocketError) ||
    [Errno::ECONNRESET, Errno::ECONNREFUSED, Errno::ETIMEDOUT, Errno::EHOSTUNREACH, Errno::ENETUNREACH, Errno::EPIPE].any? { |type| error.is_a?(type) } ||
    (error.class.ancestors.map(&:name) & %w[Faraday::TimeoutError Faraday::ConnectionFailed]).any?
  # Explicit permanent HTTP/API rejections win even if wrapped in a network error.
  return nil unless code == 429 || code.between?(500, 599) || (code.zero? && network_error)

  delay = [5 * 2**[attempt, 6].min, 300].min
  params = data['parameters'] || data[:parameters] || {}
  retry_after = params.is_a?(Hash) ? (params['retry_after'] || params[:retry_after]).to_i : 0
  code == 429 ? [delay, retry_after].max : delay
end

def run_video_feed_connection(target, connector: method(:video_feed_connect), sleeper: ->(seconds) { sleep seconds })
  attempt = 0
  feed = nil
  loop do
    begin
      feed = connector.call(target)
      @video_feed = feed
      @video_feed_startup_state = :ready
      puts 'Video feed enabled: all groups, private chats with consent, anonymous publications'
      break
    rescue => error
      delay = video_feed_connection_retry_delay(error, attempt)
      unless delay
        @video_feed_startup_state = :disabled
        puts "Video feed disabled: #{error.class}"
        return
      end
      @video_feed_startup_state = :connecting
      attempt += 1
      puts "Video feed connection retry: #{error.class}, attempt=#{attempt}, delay=#{delay}s"
      sleeper.call(delay)
    end
  end

  loop do
    begin
      # Never recreate a live store or retry ambiguous sends here. Publication
      # has its own persisted retry/uncertain policy in VideoFeed#process_next.
      feed.process_next
    rescue => error
      puts "Video feed worker error: #{error.class}"
    end
    sleeper.call(2)
  end
end

def start_video_feed(_bot)
  target = ENV['VIDEO_FEED_CHANNEL'].to_s.strip
  return if target.empty?

  VIDEO_FEED_START_MUTEX.synchronize do
    return @video_feed_worker if @video_feed_worker&.alive?
    # A store with a dead worker needs investigation, not an implicit reload
    # that could race with an in-flight publication or overwrite newer state.
    return if @video_feed

    @video_feed_startup_state = :connecting
    @video_feed_worker = Thread.new { run_video_feed_connection(target) }
  end
end

def video_feed_unavailable_message
  if @video_feed_startup_state == :connecting
    'Побочка временно недоступна: переподключаюсь к Telegram автоматически. Видео пока не публикуются. Попробуй /privacy чуть позже.'
  else
    'Лента сейчас отключена. Видео не публикуются.'
  end
end
