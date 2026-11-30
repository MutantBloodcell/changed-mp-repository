require 'sinatra/base'
require 'faye/websocket'
require 'json'
require_relative \
  'cmpnet/protocol'
require_relative \
  'cmpnet/auth'
require_relative \
  'cmpnet/servers'
require_relative \
  'cmpnet/realtime'

class CMPServerApp < Sinatra::Base
  set :protection, false

  REG =
    CMPNet::ServerRegistry.new
  RT =
    CMPNet::RealtimeHandler.new(
      REG
    )
  HRELAY =
    CMPNet::HttpRelay.new(REG)

  before do
  headers "Access-Control-Allow-Origin" => "*", "Access-Control-Allow-Methods" => "GET, POST, OPTIONS", "Access-Control-Allow-Headers" => "Content-Type"
    if Faye::WebSocket
       .websocket?(env)
      ws = Faye::WebSocket.new(
        env, nil, { ping: 25 }
      )
      RT.handle(ws)
      halt ws.rack_response
    end
    content_type :json
  end

  get '/' do
    h = 'changed-mp-repository'
    d = 'onrender.com'
    {
      game: 'Changed MP',
      protocol:
        CMPNet::PROTOCOL_VERSION,
      status: 'online',
      url: "https://#{h}.#{d}"
    }.to_json
  end

  post '/api/auth/register' do
    b = request.body.read
    data = JSON.parse(b) \
      rescue {}
    res = CMPNet::Auth.register(
      data['username'],
      data['password']
    )
    status(res[:ok] ? 200 : 400)
    res.to_json
  end

  post '/api/auth/login' do
    b = request.body.read
    data = JSON.parse(b) \
      rescue {}
    res = CMPNet::Auth.login(
      data['username'],
      data['password']
    )
    status(res[:ok] ? 200 : 401)
    res.to_json
  end

  get '/api/accounts' do
  raw = CMPNet::Firebase.get("users")
  list = []
  if raw.is_a?(Hash)
    raw.each do |k, v|
      next unless v.is_a?(Hash)
      list << { username: v["username"] || k, role: v["role"] || "player", banned: v["banned"] == true }
    end
  end
  order = { "system" => 0, "dev" => 1, "admin" => 2, "player" => 3 }
  list.sort_by! { |u| [order[u[:role]] || 9, u[:username].to_s.downcase] }
  { ok: true, accounts: list }.to_json
end

get '/api/servers' do
    {
      ok: true,
      servers: REG.list
    }.to_json
  end

post '/api/servers/create' do
  b = request.body.read
  d = JSON.parse(b) \
    rescue {}
  u = CMPNet::Auth.
      verify_token(
        d['token'].to_s
      )
  unless u
    status 401
    return {
      ok: false,
      error: 'Unauthorized'
    }.to_json
  end
  res = REG.create_server(
    u[:username],
    d['name'],
    d['filtering_enabled']
  )
  status(res[:ok] ? 200 : 400)
  res.to_json
end

post '/api/net/poll' do

    b = request.body.read
    data = JSON.parse(b) \
      rescue {}
    res = HRELAY.push_in(
      data['token'].to_s,
      data['packets'] || []
    )
    unless res
      status 401
      return {
        ok: false,
        error: 'Bad token'
      }.to_json
    end
    res.to_json
  end
end

if __FILE__ == $0
  p = (ENV['PORT'] || 4567)
      .to_i
  CMPServerApp.run!(
    host: '0.0.0.0',
    port: p,
    server: 'puma'
  )
end
