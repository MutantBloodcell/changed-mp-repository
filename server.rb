require "sinatra"
require "json"
require "net/http"
require "uri"
require "digest"
require "zlib"

set :bind, "0.0.0.0"
set :port, (ENV["PORT"] || 4567).to_i
disable :protection

DEFAULT_FB = ["https://", "changed-mp-default-rtdb", ".firebaseio.com"].join
FB_URL  = (ENV["FIREBASE_DB_URL"] || DEFAULT_FB).sub(%r{/+$}, "")
FB_AUTH = ENV["FIREBASE_DB_SECRET"].to_s
MAGIC   = "CMP1".b

$cmp_sessions = {}
$cmp_seq = 0
$lobbies = { "global-rp-1" => { "id" => "global-rp-1", "name" => "Global RP 1", "players" => {} } }

before { content_type :json }

helpers do
  def fb_uri(path)
    q = FB_AUTH.empty? ? "" : "?auth=#{FB_AUTH}"
    URI.parse("#{FB_URL}/#{path.sub(%r{^/+}, '')}.json#{q}")
  end

  def fb_get(path)
    res = Net::HTTP.get_response(fb_uri(path))
    res.is_a?(Net::HTTPSuccess) ? (JSON.parse(res.body) rescue nil) : nil
  rescue Exception; nil; end

  def fb_put(path, obj)
    uri = fb_uri(path)
    http = Net::HTTP.new(uri.host, uri.port); http.use_ssl = (uri.scheme == "https")
    req = Net::HTTP::Put.new(uri.request_uri, "Content-Type" => "application/json")
    req.body = obj.to_json
    http.request(req).is_a?(Net::HTTPSuccess)
  rescue Exception; false; end

  def fb_patch(path, obj)
    uri = fb_uri(path)
    http = Net::HTTP.new(uri.host, uri.port); http.use_ssl = (uri.scheme == "https")
    req = Net::HTTP::Patch.new(uri.request_uri, "Content-Type" => "application/json")
    req.body = obj.to_json
    http.request(req).is_a?(Net::HTTPSuccess)
  rescue Exception; false; end

  def parse_body; raw = request.body.read.to_s; raw.empty? ? {} : (JSON.parse(raw) rescue {}); end
  def pass_hash(u, p); Digest::SHA256.hexdigest("CMP_V3_SALT:#{u.upcase}:#{p}"); end

  def find_user(u)
    clean = u.to_s.strip; return nil if clean.empty?
    direct = fb_get("users/#{clean}") || fb_get("users/#{clean.upcase}")
    return direct if direct.is_a?(Hash) && direct["username"]
    all = fb_get("users")
    all.is_a?(Hash) ? all.values.find { |v| v.is_a?(Hash) && v["username"].to_s.casecmp?(clean) } : nil
  end

  def role_rank(r); { "system" => 4, "dev" => 3, "admin" => 2, "player" => 1 }[r.to_s.downcase] || 1; end

  def verify_actor(u, tok)
    rec = find_user(u)
    return nil unless rec && !tok.to_s.empty? && rec["token"] == tok.to_s
    rec["role"] = "system" if rec["username"].to_s.casecmp?("System")
    rec
  end
end

get "/" do
  { ok: true, service: "ChangedMP v3", protocol: "CMP1", status: "online" }.to_json
end

post "/v1/cmp/frame" do
  d = parse_body
  bin = d["frame"].to_s.unpack1("m0") rescue "".b
  halt 400, { error: "Invalid CMP1" }.to_json if bin.bytesize < 14 || bin.byteslice(0, 4) != MAGIC
  op, fl, seq, _, sid, len = bin.byteslice(4, 10).unpack("CCnnnn")
  body = bin.byteslice(14, len).to_s
  body = Zlib::Inflate.inflate(body) if (fl & 0x04) != 0
  msg = JSON.parse(body) rescue {}

  if op == 0x01
    rec = verify_actor(msg["user"], msg["token"])
    halt 403, { error: "Offline" }.to_json unless rec
    new_sid = (($cmp_seq += 1) % 65000) + 1
    $cmp_sessions[new_sid] = { user: rec["username"], role: rec["role"], ts: Time.now.to_i }
    rep = { ok: true, sid: new_sid, role: rec["role"] }.to_json
    frame = MAGIC + [0x02, 0x03, 1, seq, new_sid, rep.bytesize].pack("CCnnnn") + rep
    { ok: true, frame: [frame].pack("m0") }.to_json
  else
    $cmp_sessions[sid][:ts] = Time.now.to_i if $cmp_sessions[sid]
    rep = { ok: true }.to_json
    frame = MAGIC + [op, 0x02, seq, seq, sid, rep.bytesize].pack("CCnnnn") + rep
    { ok: true, frame: [frame].pack("m0") }.to_json
  end
end

post "/v1/players/register" do
  d = parse_body
  u = d["username"].to_s.strip; p = d["password"].to_s
  halt 400, { error: "Invalid username or password" }.to_json if u.length < 2 || p.length < 3
  halt 409, { error: "Username taken" }.to_json if find_user(u)
  role = u.casecmp?("System") ? "system" : "player"
  tok = Digest::SHA256.hexdigest("#{u}:#{Time.now.to_f}:#{rand}")
  rec = { "username" => u, "pass_hash" => pass_hash(u, p), "token" => tok, "role" => role, "bio" => "", "friends" => [], "created_at" => Time.now.to_i }
  fb_put("users/#{u}", rec)
  { ok: true, status: "ok", username: u, token: tok, role: role }.to_json
end

post "/v1/players/login" do
  d = parse_body
  u = d["username"].to_s.strip; p = d["password"].to_s
  halt 403, { error: "Banned" }.to_json if fb_get("bans/#{u.upcase}")
  rec = find_user(u)
  halt 401, { error: "Invalid credentials" }.to_json unless rec && rec["pass_hash"] == pass_hash(u, p)
  role = rec["username"].to_s.casecmp?("System") ? "system" : (rec["role"] || "player")
  { ok: true, status: "ok", username: rec["username"], token: rec["token"], role: role }.to_json
end

["/v1/players/profile", "/v1/players/profile/:username"].each do |route_path|
  get route_path do
    u = (params["username"] || params["user"]).to_s.strip
    rec = find_user(u)
    halt 404, { error: "Not found: #{u}" }.to_json unless rec
    role = rec["username"].to_s.casecmp?("System") ? "system" : (rec["role"] || "player")
    { ok: true, username: rec["username"], role: role, bio: rec["bio"].to_s, friends: rec["friends"] || [], online: true }.to_json
  end
end

post "/v1/players/profile/bio" do
  d = parse_body
  rec = verify_actor(d["username"], d["token"])
  halt 401, { error: "Unauthorized" }.to_json unless rec
  fb_patch("users/#{rec['username']}", { "bio" => d["bio"].to_s[0, 140] })
  { ok: true }.to_json
end

post "/v1/players/friends/add" do
  d = parse_body
  rec = verify_actor(d["username"], d["token"])
  halt 401, { error: "Unauthorized" }.to_json unless rec
  target = find_user(d["friend"])
  halt 404, { error: "User not found" }.to_json unless target
  list = (rec["friends"].is_a?(Array) ? rec["friends"] : []) | [target["username"]]
  fb_patch("users/#{rec['username']}", { "friends" => list })
  { ok: true, friends: list }.to_json
end

$filtering_enabled = true

get "/v1/teleport/servers" do
  { ok: true, filtering_enabled: $filtering_enabled, lobbies: $lobbies.values }.to_json
end

post "/v1/teleport/sync" do
  d = parse_body
  u = (d["user"] || d["username"]).to_s.strip
  halt 403, { error: "Offline" }.to_json unless d.key?("cmp_sid") || request.env["HTTP_X_CMPNET"].to_s == "1"
  halt 403, { error: "kicked" }.to_json if fb_get("kicks/#{u.upcase}")
  rec = verify_actor(u, d["token"])
  halt 401, { error: "Unauthorized" }.to_json unless rec

  lid = (d["lobby"] || "global-rp-1").to_s
  $lobbies[lid] ||= { "id" => lid, "name" => lid, "players" => {} }
  prev = $lobbies[lid]["players"][u.upcase]
  nx, ny, nmap = d["x"].to_i, d["y"].to_i, d["map"].to_i

  if $filtering_enabled && role_rank(rec["role"]) < 2 && prev
    same_map = (prev["map"].to_i == nmap)
    dx = (nx - prev["x"].to_i).abs
    dy = (ny - prev["y"].to_i).abs
    halt 200, { ok: true, filtering_enabled: true, replicated: false, players: $lobbies[lid]["players"] }.to_json if !same_map || dx > 6 || dy > 6
  end

  $lobbies[lid]["players"][u.upcase] = {
    "username" => rec["username"], "role" => rec["role"],
    "x" => nx, "y" => ny, "dir" => d["dir"].to_i, "map" => nmap,
    "chat" => d["chat"].to_s, "ts" => Time.now.to_f
  }
  { ok: true, filtering_enabled: $filtering_enabled, players: $lobbies[lid]["players"] }.to_json
end

post "/v1/admin/filtering" do
  d = parse_body
  actor = verify_actor(d["admin"] || d["user"], d["token"])
  halt 403, { error: "Forbidden" }.to_json unless actor && role_rank(actor["role"]) >= 3
  $filtering_enabled = d.key?("enabled") ? !!d["enabled"] : !$filtering_enabled
  { ok: true, filtering_enabled: $filtering_enabled }.to_json
end

post "/v1/admin/kick" do
  d = parse_body
  actor = verify_actor(d["admin"] || d["user"], d["token"])
  halt 403, { error: "Forbidden" }.to_json unless actor && role_rank(actor["role"]) >= 2
  t = d["target"].to_s.strip
  $lobbies.each_value { |l| l["players"].delete(t.upcase) }
  fb_put("kicks/#{t.upcase}", { by: actor["username"], ts: Time.now.to_i })
  { ok: true }.to_json
end

post "/v1/admin/ban" do
  d = parse_body
  actor = verify_actor(d["admin"] || d["user"], d["token"])
  halt 403, { error: "Forbidden" }.to_json unless actor && role_rank(actor["role"]) >= 2
  t = d["target"].to_s.strip
  fb_put("bans/#{t.upcase}", { by: actor["username"], ts: Time.now.to_i })
  { ok: true }.to_json
end

post "/v1/admin/unban" do
  d = parse_body
  actor = verify_actor(d["admin"] || d["user"], d["token"])
  halt 403, { error: "Forbidden" }.to_json unless actor && role_rank(actor["role"]) >= 2
  t = d["target"].to_s.strip
  fb_put("bans/#{t.upcase}", nil)
  { ok: true }.to_json
end

post "/v1/admin/set-role" do
  d = parse_body
  actor = verify_actor(d["admin"] || d["user"], d["token"])
  halt 403, { error: "Forbidden" }.to_json unless actor && role_rank(actor["role"]) >= 3
  target = find_user(d["target"])
  r = d["role"].to_s.downcase
  halt 400, { error: "Invalid target or role" }.to_json unless target && %w[system dev admin player].include?(r)
  fb_patch("users/#{target['username']}", { "role" => r })
  { ok: true, username: target["username"], role: r }.to_json
end

post "/v1/datastores/set" do
  d = parse_body
  rec = verify_actor(d["username"], d["token"])
  halt 401, { error: "Unauthorized" }.to_json unless rec
  slot = (d["slot"] || "1").to_s.gsub(/[^0-9a-zA-Z_-]/, "")
  fb_put("saves/#{rec['username']}/slot_#{slot}", { data: d["data"].to_s, updated_at: Time.now.to_i })
  { ok: true }.to_json
end

get "/v1/datastores/get" do
  rec = verify_actor(params["username"], params["token"])
  halt 401, { error: "Unauthorized" }.to_json unless rec
  slot = (params["slot"] || "1").to_s.gsub(/[^0-9a-zA-Z_-]/, "")
  saved = fb_get("saves/#{rec['username']}/slot_#{slot}")
  { ok: true, data: (saved.is_a?(Hash) ? saved["data"].to_s : "") }.to_json
end
