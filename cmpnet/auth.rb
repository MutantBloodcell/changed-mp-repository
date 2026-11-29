require 'bcrypt'
require 'securerandom'
require_relative 'firebase'

module CMPNet
  module Auth
    ROLES = %w[
      player admin dev system
    ].freeze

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
      make_session(c, rec)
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

      make_session(c, u)
    end

    def self.make_session(c, u)
      tok = SecureRandom.hex(24)
      ses = {
        username: u['username'],
        key: c,
        role: u['role'] ||
              'player',
        expires_at:
          Time.now.to_i +
          86_400 * 7
      }
      Firebase.put(
        "sessions/#{tok}", ses
      )
      {
        ok: true,
        token: tok,
        username: ses[:username],
        role: ses[:role]
      }
    end

    def self.verify_token(tok)
      return nil if
        tok.to_s.empty?
      ses = Firebase.get(
        "sessions/#{tok}"
      )
      return nil unless ses
      return nil if
        ses['expires_at'].to_i <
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
