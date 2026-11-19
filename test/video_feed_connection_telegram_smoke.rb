# frozen_string_literal: true

ENV['TELEGRAM_BOT_TOKEN'] = '000:connection-tests'
require_relative '../lib/telegram_instwitter_bot/config'
require_relative '../lib/telegram_instwitter_bot/runtime_helpers'
require_relative '../lib/telegram_instwitter_bot/media_jobs'
require_relative '../lib/telegram_instwitter_bot/video_feed'

def check(condition, description); raise description unless condition; end
class StopFeedSmoke < StandardError; end

user = { id: 42, is_bot: true, first_name: 'Fixture', username: 'fixture_bot' }
chat = { id: -10042, type: 'channel', title: 'Fixture', username: 'fixture', accent_color_id: 1, max_reaction_count: 11 }
admin = { status: 'administrator', user: user, can_be_edited: false, is_anonymous: false,
          can_manage_chat: true, can_delete_messages: true, can_manage_video_chats: true,
          can_restrict_members: true, can_promote_members: true, can_change_info: true,
          can_invite_users: true, can_post_stories: true, can_edit_stories: true,
          can_delete_stories: true, can_post_messages: true }
video = { message_id: 100, date: 1, chat: { id: 10, type: 'private' },
          video: { file_id: 'file', file_unique_id: 'unique', width: 640, height: 480, duration: 3 } }
attempts, captions, notices = 0, [], []
mode = :recover
stubs = Faraday::Adapter::Test::Stubs.new do |stub|
  stub.post('/bot000:connection-tests/getChat') do
    attempts += 1
    raise Faraday::TimeoutError, 'simulated startup timeout' if mode == :recover && attempts == 1
    if mode == :recover && attempts == 2
      [503, {}, JSON.generate(ok: false, error_code: 503, description: 'Unavailable')]
    else
      [200, {}, JSON.generate(ok: true, result: chat)]
    end
  end
  stub.post('/bot000:connection-tests/getMe') { [200, {}, JSON.generate(ok: true, result: user)] }
  stub.post('/bot000:connection-tests/getChatMember') do
    if mode == :recover && attempts == 3
      [429, {}, JSON.generate(ok: false, error_code: 429, description: 'Wait', parameters: { retry_after: 45 })]
    else
      [200, {}, JSON.generate(ok: true, result: admin.merge(can_post_messages: mode != :no_rights))]
    end
  end
  stub.post('/bot000:connection-tests/editMessageCaption') do |env|
    params = URI.decode_www_form(env.body).to_h
    captions << params
    Telegram::Bot::Types::InlineKeyboardMarkup.new(JSON.parse(params.fetch('reply_markup'), symbolize_names: true))
    [200, {}, JSON.generate(ok: true, result: video)]
  end
  stub.post('/bot000:connection-tests/sendMessage') do |env|
    notices << URI.decode_www_form(env.body).to_h
    [200, {}, JSON.generate(ok: true, result: video)]
  end
end
api = Telegram::Bot::Api.new('000:connection-tests')
api.instance_variable_set(:@connection, Faraday.new do |builder|
  builder.request :multipart
  builder.request :url_encoded
  builder.adapter :test, stubs
end)
bot = Struct.new(:api).new(api)
Dir.mktmpdir('feed-connection-smoke-') do |dir|
  Dir.chdir(dir) do
    receipt = { 'id' => 'receipt', 'status' => 'sent', 'file_id' => 'old-file', 'keys' => ['old-key'],
                'submitter' => 'user:30', 'message_id' => 50, 'created_at' => 1, 'next_at' => 0, 'attempts' => 1 }
    initial = { 'version' => 1, 'channel_id' => -10042, 'jobs' => [receipt], 'banned' => ['user:20'],
                'preferences' => { 'user:10' => 'off' } }
    File.write('video_feed.json', JSON.generate(initial))
    original = File.read('video_feed.json')
    waits = []
    connector = ->(target) { video_feed_connect(target, api: api) }
    sleeper = lambda do |delay|
      waits << delay
      raise StopFeedSmoke if delay == 2
      check(video_feed.nil? && File.read('video_feed.json') == original, 'Failed handshake changed state')
    end
    begin
      run_video_feed_connection('@fixture', connector: connector, sleeper: sleeper)
    rescue StopFeedSmoke
      # The first normal worker iteration is enough; do not run an infinite test.
    end
    check(attempts == 4 && waits == [5, 10, 45, 2], 'Wrong startup retry sequence')
    check(@video_feed_startup_state == :ready && video_feed, 'Feed did not recover')
    check(api.connection.options.timeout == 20 && api.connection.options.open_timeout == 5, 'Unbounded startup connection')
    check(video_feed.preference('user:10') == 'off' && video_feed.stats['banned'] == 1, 'Recovery changed privacy or moderation')
    check(JSON.parse(File.read('video_feed.json'))['jobs'].first == receipt, 'Recovery changed published history')
    input = Telegram::Bot::Types::Message.new(message_id: 1, date: 1, chat: { id: 10, type: 'private' },
      from: { id: 10, is_bot: false, first_name: 'Fixture' }, text: 'https://x.com/fixture/status/1')
    handle_video_feed_privacy_command(bot, input, '/privacy')
    check(notices.last.fetch('text').include?('публикация твоих роликов отключена'), 'Privacy command still says feed unavailable')
    item = prepare_video_feed_items(bot, input, [{ link: input.text, source: :twitter }]).first
    check(item[:feed_context].nil? && item[:feed_control], 'Opt-out lost or per-video control missing')
    attach_video_feed_control(bot, Telegram::Bot::Types::Message.new(video), control: item[:feed_control], context: nil,
      keys: ['fixture-key'], visual: nil, caption: 'Видео из Twitter')
    check(captions.size == 1 && captions.first['caption'] == 'Видео из Twitter', 'Clean caption/button attachment did not recover')
    keyboard = JSON.parse(captions.first.fetch('reply_markup'))['inline_keyboard'].flatten
    check(keyboard.map { |b| b['text'] } == ['В Побочку', 'Не публиковать'], 'Missing recovered buttons')
    check(video_feed.stats.fetch('queued', 0).zero?, 'Recovery published an opted-out video')

    saved = File.read('video_feed.json'); @video_feed = nil; mode = :no_rights
    run_video_feed_connection('@fixture', connector: connector, sleeper: ->(_) { raise 'Retried missing permissions' })
    check(@video_feed_startup_state == :disabled && File.read('video_feed.json') == saved, 'Permissions failure changed state')
    mode = :healthy; File.write('video_feed.json', '{broken')
    run_video_feed_connection('@fixture', connector: connector, sleeper: ->(_) { raise 'Retried corrupt state' })
    check(@video_feed_startup_state == :disabled && File.read('video_feed.json') == '{broken', 'Corrupt state was reset')
  end
end
stubs.verify_stubbed_calls
check(video_feed_connection_retry_delay(Faraday::ConnectionFailed.new('fixture'), 0) == 5, 'Connection failure not retried')
puts 'PASS: native timeout/503/429 recovery, bounded HTTP, privacy/buttons restored, no unauthorized publication or state reset; no network'
