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

  options '*' do
  200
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
  now = Time.now.to_i
  sess = (HRELAY.instance_variable_get(:@sessions) || {}) rescue {}
  by_sid = Hash.new { |h, k| h[k] = [] }
  sess.each_value do |st|
    next unless st.is_a?(Hash) && st[:sid] && (now - st[:seen].to_i) <= 20
    u = st[:user] || {}
    by_sid[st[:sid].to_s] << { username: u[:username].to_s, role: (u[:role] || "player").to_s }
  end
  srvs = REG.list.map do |sv|
    plist = by_sid[sv[:id].to_s]
    cnt = [sv[:online].to_i, plist.size].max
    sv.merge(online: cnt, players: plist)
  end
  { ok: true, servers: srvs }.to_json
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

  ROLE_RANK = { "player" => 0, "admin" => 1, "dev" => 2, "system" => 3 }.freeze

  helpers do
    def auth_user(d)
      tok = (d["token"] || request.env["HTTP_AUTHORIZATION"].to_s.sub(/^Bearer\s+/i, "")).to_s
      CMPNet::Auth.verify_token(tok)
    end

    def require_staff(d)
      u = auth_user(d)
      halt 401, { ok: false, error: "Unauthorized" }.to_json unless u
      rank = ROLE_RANK[u[:role].to_s] || 0
      halt 403, { ok: false, error: "Staff only" }.to_json if rank < 1
      [u, rank]
    end

    def dm_key(a, b)
      [CMPNet::Auth.norm(a), CMPNet::Auth.norm(b)].sort.join("__")
    end
  end

  post '/api/admin/role' do
    d = JSON.parse(request.body.read) rescue {}
    actor, my_rank = require_staff(d)
    tgt = d['username'].to_s.strip
    new_role = d['role'].to_s.strip.downcase
    return { ok: false, error: "Invalid role" }.to_json unless %w[player admin dev].include?(new_role)
    return { ok: false, error: "Insufficient rank" }.to_json if (ROLE_RANK[new_role] || 0) >= my_rank && actor[:role] != "system"
    cur = CMPNet::Firebase.get("users/#{CMPNet::Auth.norm(tgt)}")
    return { ok: false, error: "User not found" }.to_json unless cur.is_a?(Hash)
    tgt_rank = ROLE_RANK[cur["role"].to_s] || 0
    return { ok: false, error: "Cannot modify higher/equal staff" }.to_json if tgt_rank >= my_rank && actor[:role] != "system"
    ok = CMPNet::Auth.set_role(tgt, new_role)
    { ok: ok, error: ok ? nil : "Failed" }.to_json
  end

  post '/api/admin/ban' do
    d = JSON.parse(request.body.read) rescue {}
    actor, my_rank = require_staff(d)
    tgt = d['username'].to_s.strip
    dur = d['duration'].to_s.strip
    dur = "perm" if dur.empty?
    rsn = d['reason'].to_s.strip
    cur = CMPNet::Firebase.get("users/#{CMPNet::Auth.norm(tgt)}")
    return { ok: false, error: "User not found" }.to_json unless cur.is_a?(Hash)
    tgt_rank = ROLE_RANK[cur["role"].to_s] || 0
    return { ok: false, error: "Cannot ban higher/equal staff" }.to_json if tgt_rank >= my_rank
    res = CMPNet::Auth.ban_user(tgt, dur, rsn)
    { ok: !res.nil?, ban: res, error: res ? nil : "Invalid duration (use 1h, 24h, 7d, perm)" }.to_json
  end

  post '/api/admin/unban' do
    d = JSON.parse(request.body.read) rescue {}
    require_staff(d)
    tgt = d['username'].to_s.strip
    c = CMPNet::Auth.norm(tgt)
    cur = CMPNet::Firebase.get("users/#{c}")
    return { ok: false, error: "User not found" }.to_json unless cur.is_a?(Hash)
    CMPNet::Firebase.patch("users/#{c}", { banned: false, ban_reason: "", ban_until: 0, ban_dur: "" })
    { ok: true }.to_json
  end

  post '/api/admin/fe' do
    d = JSON.parse(request.body.read) rescue {}
    require_staff(d)
    sid = d['server_id'].to_s.strip
    val = d['filtering_enabled'] == true
    ok = REG.set_fe(sid, val)
    { ok: !!ok, error: ok ? nil : "Server not found" }.to_json
  end

  post '/api/dm/thread' do
    d = JSON.parse(request.body.read) rescue {}
    u = auth_user(d)
    halt 401, { ok: false, error: "Login required" }.to_json unless u
    peer = d['to'].to_s.strip
    return { ok: false, error: "Target required" }.to_json if peer.empty?
    raw = CMPNet::Firebase.get("dms/#{dm_key(u[:username], peer)}")
    msgs = raw.is_a?(Hash) ? raw.values.select { |m| m.is_a?(Hash) }.sort_by { |m| m["at"].to_i } : []
    { ok: true, messages: msgs.last(50) }.to_json
  end

  post '/api/dm/send' do
    d = JSON.parse(request.body.read) rescue {}
    u = auth_user(d)
    halt 401, { ok: false, error: "Login required" }.to_json unless u
    peer = d['to'].to_s.strip
    txt = d['text'].to_s.strip[0, 300]
    return { ok: false, error: "Recipient and message required" }.to_json if peer.empty? || txt.empty?
    cur = CMPNet::Firebase.get("users/#{CMPNet::Auth.norm(peer)}")
    return { ok: false, error: "User not found" }.to_json unless cur.is_a?(Hash)
    k = dm_key(u[:username], peer)
    id = "#{Time.now.to_i}_#{rand(1000..9999)}"
    msg = { from: u[:username], role: u[:role], to: cur["username"] || peer, text: txt, at: Time.now.to_i }
    CMPNet::Firebase.patch("dms/#{k}/#{id}", msg)
    { ok: true, message: msg }.to_json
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
