require 'bcrypt'
require 'openssl'
require 'base64'
require 'json'
require_relative 'firebase'

module CMPNet
  module Auth
    ROLES = %w[
      player admin dev system
    ].freeze

    TTL_30D = 30 * 86_400

    def self.secret
      s = ENV['SESSION_SECRET']
          .to_s.strip
      s = ENV['FIREBASE_SECRET']
          .to_s.strip if s.empty?
      s.empty? ?
        'cmp_stateless_key' : s
    end

    def self.sign(raw)
      OpenSSL::HMAC.hexdigest(
        'SHA256', secret, raw
      )
    end

    def self.norm(name)
      name.to_s.strip.downcase
          .gsub(/[^a-z0-9_]/, '')
    end

    def self.parse_dur(str)
      s = str.to_s.strip.downcase
      if s == 'perm' ||
         s == 'permanent'
        return [0, 'Permanent']
      end
      if s =~ /^(\d+)h$/
        hrs = $1.to_i
        return [
          Time.now.to_i +
            hrs * 3600,
          "#{hrs} hour(s)"
        ]
      end
      if s =~ /^(\d+)d$/
        days = $1.to_i
        return [
          Time.now.to_i +
            days * 86_400,
          "#{days} day(s)"
        ]
      end
      nil
    end

    def self.check_ban(u)
      return nil unless
        u && u['banned']
      until_ts =
        u['ban_until'].to_i
      if until_ts > 0 &&
         Time.now.to_i >=
           until_ts
        c = norm(u['username'])
        Firebase.patch(
          "users/#{c}",
          {
            banned: false,
            ban_reason: '',
            ban_until: 0
          }
        )
        return nil
      end
      {
        ok: false,
        banned: true,
        reason:
          u['ban_reason'].to_s,
        ban_until: until_ts,
        duration:
          u['ban_dur'].to_s
      }
    end

    def self.register(user, pass)
      c = norm(user)
      unless c.length.between?(
        3, 16
      )
        return {
          ok: false,
          error: 'Name 3-16 chars'
        }
      end
      if pass.to_s.length < 6
        return {
          ok: false,
          error: 'Pass 6+ chars'
        }
      end

      ex = Firebase.get(
        "users/#{c}"
      )
      if ex
        return {
          ok: false,
          error: 'Name taken'
        }
      end

      dv = norm(
        ENV['DEV_USERNAME'].to_s
      )
      role =
        if c == 'system'
          'system'
        elsif !dv.empty? &&
              c == dv
          'dev'
        else
          'player'
        end

      rec = {
        username: user.strip,
        password_hash:
          BCrypt::Password
          .create(pass),
        role: role,
        banned: false,
        ban_reason: '',
        ban_until: 0,
        ban_dur: '',
        created_at: Time.now.to_i
      }

      Firebase.put(
        "users/#{c}", rec
      )
      make_token(c, rec)
    end

    def self.login(user, pass)
      c = norm(user)
      u = Firebase.get(
        "users/#{c}"
      )
      unless u
        return {
          ok: false,
          error: 'Bad login'
        }
      end

      ban = check_ban(u)
      return ban if ban

      hash = BCrypt::Password.new(
        u['password_hash']
      )
      unless hash == pass.to_s
        return {
          ok: false,
          error: 'Bad login'
        }
      end

      make_token(c, u)
    end

    def self.make_token(c, u)
      r = u['role'] || 'player'
      un = u['username']
      exp = Time.now.to_i +
            TTL_30D
      pay = {
        username: un,
        key: c,
        role: r,
        exp: exp
      }.to_json
      b64 = Base64
            .urlsafe_encode64(
              pay
            )
      sig = sign(b64)
      {
        ok: true,
        token: "#{b64}.#{sig}",
        username: un,
        role: r,
        expires_at: exp
      }
    end

    def self.verify_token(tok)
      pts = tok.to_s.split('.')
      return nil unless
        pts.size == 2
      b64, sig = pts
      return nil unless
        sign(b64) == sig

      raw = Base64
            .urlsafe_decode64(
              b64
            )
      ses = JSON.parse(raw)
      return nil if
        ses['exp'].to_i <
        Time.now.to_i

      u = Firebase.get(
        "users/#{ses['key']}"
      )
      return nil unless u
      ban = check_ban(u)
      return ban if ban

      {
        username: u['username'],
        key: ses['key'],
        role: u['role'] ||
              'player'
      }
    rescue Exception
      nil
    end

    def self.set_role(tgt, r)
      return false unless
        ROLES.include?(r)
      c = norm(tgt)
      u = Firebase.get(
        "users/#{c}"
      )
      return false unless u
      Firebase.patch(
        "users/#{c}",
        { role: r }
      )
      true
    end

    def self.ban_user(
      tgt, dur_str, reason
    )
      c = norm(tgt)
      u = Firebase.get(
        "users/#{c}"
      )
      return nil unless u
      parsed = parse_dur(
        dur_str
      )
      return nil unless parsed
      until_ts, dur_lbl = parsed
      rsn = reason.to_s.strip
      rsn = 'No reason given' \
        if rsn.empty?

      Firebase.patch(
        "users/#{c}",
        {
          banned: true,
          ban_reason: rsn,
          ban_until: until_ts,
          ban_dur: dur_lbl
        }
      )
      {
        username: u['username'],
        reason: rsn,
        ban_until: until_ts,
        duration: dur_lbl
      }
    end
  end
end
