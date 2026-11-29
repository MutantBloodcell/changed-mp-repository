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
      if u['banned']
        return {
          ok: false,
          error: 'Account banned'
        }
      end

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
      pay = {
        username: un,
        key: c,
        role: r,
        exp: Time.now.to_i +
             86_400 * 30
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
        role: r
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
      return nil if
        !u || u['banned']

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

    def self.ban_user(tgt, b)
      c = norm(tgt)
      u = Firebase.get(
        "users/#{c}"
      )
      return false unless u
      Firebase.patch(
        "users/#{c}",
        { banned: b }
      )
      true
    end
  end
end
